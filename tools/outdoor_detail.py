"""Generate repeatable UV detail for the KayKit scene experiments."""
import json
from pathlib import Path
from tempfile import TemporaryDirectory

import numpy as np
from PIL import Image, ImageDraw
import trimesh

from import_gltf import convert


def quad_mesh(quads, uv, material):
    vertices = np.asarray(quads).reshape(-1, 3)
    indices = np.arange(len(quads))[:, None, None]*4 + np.array([[0,1,2],[2,3,0]])
    tex = trimesh.visual.TextureVisuals(uv=np.tile(uv, (len(quads), 1)), material=material)
    return trimesh.Trimesh(vertices, indices.reshape(-1, 3), process=False, visual=tex)


def understory():
    rng = np.random.default_rng(738)
    # A group of lance-shaped leaves. Keep green RGB beyond the cutout
    # to avoid dark borders when sampling the lower resolution levels.
    img = Image.new('RGBA', (256, 256), (95, 153, 43, 0))
    draw = ImageDraw.Draw(img)
    for j in range(28):
        origin = rng.uniform(78,178)
        h = rng.uniform(75,220)
        lean = rng.uniform(-109,109)
        width = rng.uniform(5,14)
        t = np.linspace(0,1,24)
        x = origin + lean*t**1.45
        y = 257 - h*t + .45*abs(lean)*t**3
        r = width*np.sin(t*np.pi)**.85
        green = int(rng.uniform(105,196))
        for sign, bright in ((1,0),(-1,18)):
            outline = list(zip(x+sign*r, y)) + list(zip(x[::-1],y[::-1]))
            draw.polygon(outline, fill=(green//2+bright, green+bright, 34+bright, 255))
    mat = trimesh.visual.material.PBRMaterial(baseColorTexture=img, alphaMode='MASK',
        alphaCutoff=.5, doubleSided=True, roughnessFactor=.81, metallicFactor=0)
    quads = []
    for sign in (-1,1):
        for _ in range(115):
            center = np.array([sign*rng.uniform(1.26,4.8), -.018, rng.uniform(-4,19)])
            height = rng.uniform(.28,.91)
            for angle in rng.uniform(0,np.pi)+np.arange(2)*np.pi/2:
                side = np.array([np.cos(angle),0,np.sin(angle)])*height*.64
                up = np.array([rng.uniform(-.14,.14),height,rng.uniform(-.14,.14)])
                quads.append([center-side,center+side,center+side+up,center-side+up])
    return quad_mesh(quads, [[0,0],[1,0],[1,1],[0,1]], mat)


def asphalt():
    rng = np.random.default_rng(377)
    # Periodic aggregate and a fine groove pattern to expose grazing blur.
    size = 512
    y, x = np.indices((size, size))
    grain = rng.standard_normal((size,size))
    groove = np.cos(2*np.pi*(x*57/size + .11*np.sin(y*2*np.pi/size)))
    flecks = (grain > 1.25)*32
    tone = np.clip(80 + grain*19 + flecks + 9*groove, 20, 195)
    rgb = np.stack([tone*.94, tone, tone*1.09],axis=-1)
    height = grain*.035 + .027*groove
    dx, dy = [np.roll(height,1,k)-np.roll(height,-1,k) for k in (1,0)]
    n = np.stack([dx,dy,np.ones_like(dx)],axis=-1)
    n /= np.linalg.norm(n,axis=-1,keepdims=True)
    rough = np.clip(157+grain*34+groove*22,64,240)
    mr = np.stack([np.full_like(dx,255),rough,np.zeros_like(dx)],axis=-1)
    mat = trimesh.visual.material.PBRMaterial(baseColorTexture=Image.fromarray(rgb.astype('uint8')),
        normalTexture=Image.fromarray(np.rint(127.5*(n+1)).astype('uint8')),
        metallicRoughnessTexture=Image.fromarray(mr.astype('uint8')), metallicFactor=0, roughnessFactor=1)
    return quad_mesh([[[-70,0,-60],[-70,0,80],[70,0,80],[70,0,-60]]],
                     [[0,0],[0,70],[70,70],[70,0]], mat)


def add_detail(scene, folder, forest):
    key = 'understory' if forest else 'asphalt'
    mesh = understory() if forest else asphalt()
    with TemporaryDirectory() as temp:
        src = Path(temp)/(key+'.glb')
        src.write_bytes(trimesh.exchange.gltf.export_glb(mesh.scene(), include_normals=True))
        dest = Path(temp)/'baked'
        model = json.loads(convert(src,dest).read_text())
        gltf = json.loads((dest/'part0.gltf').read_text())
        gltf['buffers'][0]['uri'] = key+'.bin'
        (folder/(key+'.gltf')).write_text(json.dumps(gltf,indent=2)+'\n')
        (folder/(key+'.bin')).write_bytes((dest/'part0.bin').read_bytes())
        (folder/(key+'.rgba')).write_bytes((dest/'pbr.rgba').read_bytes())
    prefix = 'assets/cc0/outdoors/'+key
    scene['gltfAtlas'] = dict(model['gltfAtlas'],file=prefix+'.rgba')
    scene['maxAnisotropy'] = 8
    mat = model['materials']['part0']
    obj = dict(name=key, type='mesh', asset=prefix+'.gltf',material=key)
    if forest:
        scene['wind'] = dict(direction=[1,.34], frequency=.78, wavelength=5.8)
        mat.update(leafTransmission=.28, windAmplitude=.135, windUseUV=True)
        for crown in ('paint5', 'paint6'):
            if crown in scene['materials']:
                scene['materials'][crown].update(windAmplitude=.18, windBase=.9, windHeight=5.5)
        scene['objects'].append(obj)
    else:
        mat['wetness'] = scene['materials'].pop('ground')['wetness']
        scene['objects'][0] = obj
    scene['materials'][key] = mat
