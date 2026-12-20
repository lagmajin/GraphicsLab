"""Bake static glTF 2.0/GLB instances and PBR factors into a standalone scene."""
import argparse
import io
import json
from pathlib import Path
import struct
import warnings

import numpy as np
from PIL import Image
import trimesh
from gltf_atlas import Atlas


def load_model(path):
    data = path.read_bytes()
    binary = data[:4] == b'glTF'
    if binary:
        version, length, size, tag = struct.unpack_from('<III4s', data, 4)
        if version != 2 or length != len(data) or tag != b'JSON':
            raise ValueError('Expected a glTF 2.0 binary')
        doc = json.loads(data[20:20+size])
    else:
        doc = json.loads(data)
    if doc['asset']['version'] != '2.0':
        raise ValueError('Expected glTF 2.0')
    if doc.get('skins') or doc.get('animations'):
        raise ValueError('Only static models are supported')
    for mesh in doc['meshes']:
        for prim in mesh['primitives']:
            if prim.get('mode', 4) != 4 or prim.get('targets'):
                raise ValueError('Expected static triangle primitives')
    # Tag the materials before loading, since glTF names are optional and
    # need not be unique. Keep the original factor and extension values.
    specs = {}
    for i, spec in enumerate(doc.get('materials', [])):
        spec['name'] = f'mat{i}'
        specs[spec['name']] = spec
        if spec.get('alphaMode') == 'BLEND':
            warnings.warn('Alpha blending is unsupported, rendering opaque')
        if 'clearcoatNormalTexture' in spec.get('extensions', {}).get('KHR_materials_clearcoat', {}):
            warnings.warn('Separate clearcoat normals are unsupported')
    header = json.dumps(doc).encode()
    if binary:
        header += b' ' * (-len(header) % 4)
        tail = data[20+size:]
        header = struct.pack('<4sIII4s', b'glTF', 2, 20+len(header)+len(tail),
                             len(header), b'JSON') + header + tail
    model = trimesh.load_scene(io.BytesIO(header), file_type='glb' if binary else 'gltf',
                               resolver=trimesh.resolvers.FilePathResolver(str(path.resolve())),
                               process=False, merge_primitives=False)
    return model, specs


def factors(spec):
    pbr = spec.get('pbrMetallicRoughness', {})
    ext = spec.get('extensions', {})
    coat = ext.get('KHR_materials_clearcoat', {})
    emission = spec.get('emissiveFactor', [0, 0, 0])
    strength = ext.get('KHR_materials_emissive_strength', {}).get('emissiveStrength', 1)
    mask = {}
    if spec.get('alphaMode') == 'MASK':
        mask = dict(alphaCutoff=spec.get('alphaCutoff', .5),
                    alphaFactor=pbr.get('baseColorFactor', [1,1,1,1])[3])
    return dict(**mask, albedo=pbr.get('baseColorFactor', [1, 1, 1, 1])[:3],
                metal=pbr.get('metallicFactor', 1), rough=pbr.get('roughnessFactor', 1),
                emission=emission, emissionStrength=strength if any(emission) else 0,
                clearcoat=coat.get('clearcoatFactor', 0),
                clearcoatRoughness=coat.get('clearcoatRoughnessFactor', 0),
                transmission=ext.get('KHR_materials_transmission', {}).get('transmissionFactor', 0),
                ior=ext.get('KHR_materials_ior', {}).get('ior', 1.5),
                leafTransmission=ext.get('KHR_materials_diffuse_transmission', {}).get('diffuseTransmissionFactor', 0))


def face_groups(mesh, spec, colors):
    pbr = spec.get('pbrMetallicRoughness', {})
    if 'baseColorTexture' not in pbr:
        yield np.arange(len(mesh.faces)), np.ones(3)
        return
    if pbr['baseColorTexture'].get('texCoord', 0) != 0 or mesh.visual.uv is None:
        raise ValueError('Base color textures require TEXCOORD_0')
    if mesh.visual.material.baseColorTexture is None:
        warnings.warn('Missing base color texture, using baseColorFactor only')
        yield np.arange(len(mesh.faces)), np.ones(3)
        return
    uv = mesh.visual.uv[mesh.faces].mean(axis=1)
    rgb = mesh.visual.material.to_color(uv)[:, :3]
    palette = Image.fromarray(rgb[None]).quantize(colors=colors)
    ids = np.asarray(palette)[0]
    linear = np.where(rgb / 255 <= .04045, rgb / (255 * 12.92), ((rgb / 255 + .055) / 1.055)**2.4)
    for idx in np.unique(ids):
        selected = np.flatnonzero(ids == idx)
        yield selected, linear[selected].mean(axis=0)


def convert(path, dest, colors=None):
    atlas = Atlas(path) if colors is None else None
    model, specs = load_model(path)
    template = Path(__file__).resolve().parents[1]/'scenes/sky_lights.json'
    scene = json.loads(template.read_text())
    scene['materials'], scene['objects'] = {}, []
    groups = {}
    for mesh in model.dump():
        key = getattr(getattr(mesh.visual, 'material', None), 'name', None)
        spec = specs.get(key, {})
        if atlas is not None:
            mat = factors(spec)
            atlas.bind(spec, mat)
            if ('gltfMaps' in mat or 'emissionMap' in mat) and getattr(mesh.visual, 'uv', None) is None:
                raise ValueError('Textured primitive lacks TEXCOORD_0')
            groups.setdefault(json.dumps(mat), []).append(mesh)
            continue
        if spec.get('alphaMode') == 'MASK' and 'baseColorTexture' in spec.get('pbrMetallicRoughness', {}):
            raise ValueError('Textured MASK requires GPU textures. Omit --colors.')
        for indices, tint in face_groups(mesh, spec, colors):
            mat = factors(spec)
            mat['albedo'] = (np.array(mat['albedo']) * tint).tolist()
            # Strip source textures after baking, preserve transformed normals.
            part = trimesh.Trimesh(mesh.vertices, mesh.faces[indices],
                                   vertex_normals=mesh.vertex_normals, process=False)
            part.remove_unreferenced_vertices()
            groups.setdefault(json.dumps(mat), []).append(part)
    if not groups:
        raise ValueError('No triangle geometry')
    dest.mkdir(parents=True, exist_ok=False)
    for i, (material, parts) in enumerate(groups.items()):
        key = f'part{i}'
        attrs = json.loads(material)
        # Bake world-space instances. Trimesh uses a bottom-left UV origin.
        positions = np.concatenate([p.vertices for p in parts])
        normals = np.concatenate([p.vertex_normals for p in parts])
        offsets = np.cumsum([0] + [len(p.vertices) for p in parts])
        faces = np.concatenate([p.faces + offset for p, offset in zip(parts, offsets)])
        mesh = trimesh.Trimesh(positions, faces, vertex_normals=normals, process=False)
        files = trimesh.exchange.gltf.export_gltf(mesh.scene(), merge_buffers=True, include_normals=True)
        doc = json.loads(files['model.gltf'])
        buf = doc['buffers'][0]
        data = files[buf['uri']]
        if 'gltfMaps' in attrs or 'emissionMap' in attrs:
            uv = np.concatenate([p.visual.uv for p in parts]).astype('<f4')
            uv[:, 1] = 1 - uv[:, 1]
            index = len(doc['accessors'])
            doc['meshes'][0]['primitives'][0]['attributes']['TEXCOORD_0'] = index
            doc['accessors'].append(dict(bufferView=len(doc['bufferViews']), componentType=5126,
                                         count=len(uv), type='VEC2'))
            doc['bufferViews'].append(dict(buffer=0, byteOffset=len(data), byteLength=uv.nbytes))
            data += uv.tobytes()
            buf['byteLength'] = len(data)
        (dest/(key+'.bin')).write_bytes(data)
        buf['uri'] = key+'.bin'
        (dest/(key+'.gltf')).write_text(json.dumps(doc))
        scene['materials'][key] = json.loads(material)
        scene['objects'].append(dict(type='mesh', name=key, asset=key+'.gltf', material=key))
    if atlas is not None:
        atlas.write(dest, scene)
    center = model.bounds.mean(axis=0)
    span = max(float(np.linalg.norm(model.extents)), .01)
    scene['camera'].update(position=(center + span*np.array([-.58, .32, -1.52])).tolist(),
                           target=center.tolist(), focusDistance=1.66*span, fNumber=128,
                           focalLengthMm=33, velocity=[.18*span, 0, 0])
    scene['animation']['duration'] = 1
    output = dest/(path.stem+'.json')
    output.write_text(json.dumps(scene, indent=2, allow_nan=False)+'\n')
    return output


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('model', type=Path)
    cli.add_argument('new_directory', type=Path)
    cli.add_argument('--colors', type=int, choices=range(1, 33), default=None, help='Use legacy face colors instead of GPU textures')
    args = cli.parse_args()
    print(convert(args.model, args.new_directory, args.colors))
