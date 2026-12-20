"""Offline glTF image extraction and mip packing for the renderer's RGBA8 t3 slot."""
import base64
import hashlib
from io import BytesIO
import json
from pathlib import Path
import struct
from urllib.parse import unquote, unquote_to_bytes

import numpy as np
from PIL import Image


def resource(root, uri):
    if uri.startswith('data:'):
        header, body = uri.split(',', 1)
        return base64.b64decode(body) if header.endswith(';base64') else unquote_to_bytes(body)
    path = (root / unquote(uri)).resolve()
    if not path.is_relative_to(root):
        raise ValueError('External textures and buffers must be inside the model directory')
    return path.read_bytes()


def source(path):
    data = path.read_bytes()
    blob = None
    if data[:4] == b'glTF':
        size = struct.unpack_from('<I', data, 12)[0]
        doc = json.loads(data[20:20+size])
        if len(data) > 20+size:
            length, tag = struct.unpack_from('<I4s', data, 20+size)
            if tag != b'BIN\0':
                raise ValueError('Expected BIN chunk')
            blob = memoryview(data)[28+size:28+size+length]
    else:
        doc = json.loads(data)
    return doc, blob


def mip_chain(image, color):
    # Decode before averaging. Store sRGB again to retain precision in shadows.
    image = image.convert('RGBA')
    while True:
        yield image
        w, h = image.size
        if (w, h) == (1, 1):
            return
        size = (max(1, w//2), max(1, h//2))
        if color:
            channels = []
            for band in image.split()[:3]:
                v = np.asarray(band, dtype=np.float32)/255
                v = np.where(v <= .04045, v/12.92, ((v+.055)/1.055)**2.4)
                v = np.asarray(Image.fromarray(v).resize(size, Image.Resampling.BOX))
                v = np.where(v <= .0031308, 12.92*v, 1.055*v**(1/2.4)-.055)
                channels.append(Image.fromarray(np.rint(255*v).astype('uint8')))
            image = Image.merge('RGBA', (*channels, image.getchannel('A').resize(size, Image.Resampling.BOX)))
        else:
            image = Image.merge('RGBA', [b.resize(size, Image.Resampling.BOX) for b in image.split()])


def coverage_mips(image, color, threshold=None):
    """Fit each level independently to the level-zero alpha test.

    The output correction never feeds the next box filter. Equal values
    must stay together, so minimize the discrete texel-count error first.
    """
    if threshold is None or threshold <= 0 or threshold > 1:
        yield from mip_chain(image, color)
        return
    k = int(np.ceil(threshold * 255))
    target = (np.asarray(image.convert('RGBA'))[..., 3] >= k).mean()
    bins = np.arange(256)
    for i, tile in enumerate(mip_chain(image, color)):
        if i == 0:
            yield tile
            continue
        alpha = np.asarray(tile.getchannel('A'))
        counts = np.bincount(alpha.ravel(), minlength=256)
        passed = np.cumsum(counts[::-1])[::-1]
        error = np.abs(passed - target * alpha.size)
        # Preserve 0 and 255. Among equally good splits keep the original
        # cutoff as closely as possible to avoid changing bilinear edges.
        error[0] = np.inf
        split = min(np.flatnonzero(error == error.min()), key=lambda j: abs(j-k))
        if split != k:
            # Map the boundary between two byte values to the new cutoff.
            lut = np.interp(bins, [0, split-.5, 255], [0, k-.5, 255])
            corrected = tile.copy()
            corrected.putalpha(Image.fromarray(np.rint(lut).astype('uint8')[alpha]))
            tile = corrected
        yield tile


def mask_limit(tiles, threshold):
    """Stop before small discrete masks lose a quarter of either class."""
    coverage = [(np.asarray(tile.getchannel('A')) >= threshold*255).mean() for tile in tiles]
    tolerance = .25 * min(coverage[0], 1-coverage[0])
    for i, value in enumerate(coverage[1:], 1):
        if abs(value-coverage[0]) > tolerance:
            return i-1
    return len(tiles)-1


class Atlas:
    def __init__(self, path):
        self.doc, self.blob = source(path)
        self.root = path.resolve().parent
        self.cache = {}
        self.images = {}
        self.textures = []
        self.mask_limits = {}
        self.tiles = []
        self.emission = {}

    def image(self, idx):
        item = self.doc['images'][idx]
        if 'uri' in item:
            data = resource(self.root, item['uri'])
        else:
            view = self.doc['bufferViews'][item['bufferView']]
            buf = self.doc['buffers'][view['buffer']]
            raw = resource(self.root, buf['uri']) if 'uri' in buf else self.blob
            start = view.get('byteOffset', 0)
            data = raw[start:start+view['byteLength']]
        return Image.open(BytesIO(data)).convert('RGBA')

    def add(self, info, color=False, threshold=None):
        tex = self.doc['textures'][info['index']]
        sampler = self.doc['samplers'][tex['sampler']] if 'sampler' in tex else {}
        modes = [sampler.get(key, 10497) for key in ('wrapS', 'wrapT')]
        wrap = [ {10497: 0, 33071: 1, 33648: 2}[key] for key in modes ]
        # Bits 0/1 select nearest texels for magnification/minification.
        # Bits 2/3 select no mipmaps or nearest mip instead of trilinear.
        small = sampler.get('minFilter', 9987)
        mode = (int(sampler.get('magFilter') == 9728)
                | (2 if small in (9728, 9984, 9986) else 0)
                | (4 if small in (9728, 9729) else 0)
                | (8 if small in (9984, 9985) else 0))
        key = (tex['source'], color, threshold)
        if key not in self.cache:
            image = self.image(tex['source'])
            digest = (image.size, hashlib.sha256(image.tobytes()).digest(), color, threshold)
            if digest not in self.images:
                start = len(self.tiles)
                self.tiles.extend(coverage_mips(image, color, threshold))
                self.images[digest] = start, len(self.tiles)-start
            self.cache[key] = self.images[digest]
        start, levels = self.cache[key]
        entry = [start, levels, wrap[0]+4*wrap[1], mode]
        if entry not in self.textures:
            self.textures.append(entry)
        return self.textures.index(entry)

    def bind(self, spec, mat):
        pbr = spec.get('pbrMetallicRoughness', {})
        ext = spec.get('extensions', {})
        coat = ext.get('KHR_materials_clearcoat', {})
        maps = [pbr.get('baseColorTexture'), spec.get('normalTexture'),
                pbr.get('metallicRoughnessTexture'), spec.get('occlusionTexture'),
                coat.get('clearcoatTexture'), coat.get('clearcoatRoughnessTexture'),
                ext.get('KHR_materials_transmission', {}).get('transmissionTexture'),
                ext.get('KHR_materials_diffuse_transmission', {}).get('diffuseTransmissionTexture')]
        for info in maps + [spec.get('emissiveTexture')]:
            if info is None:
                continue
            transform = info.get('extensions', {}).get('KHR_texture_transform', {})
            if info.get('texCoord', 0) or any(k != 'texCoord' or v != 0 for k,v in transform.items()):
                raise ValueError('Only untransformed TEXCOORD_0 is supported')
        if any(maps):
            import warnings
            ids = []
            for i, info in enumerate(maps):
                try:
                    threshold = None
                    if i == 0 and 'alphaCutoff' in mat and mat['alphaFactor'] > 0:
                        threshold = mat['alphaCutoff'] / mat['alphaFactor']
                    ids.append(self.add(info, i == 0, threshold) if info else -1)
                    if threshold is not None and info:
                        first, count = self.textures[ids[-1]][:2]
                        if first not in self.mask_limits:
                            self.mask_limits[first] = mask_limit(self.tiles[first:first+count], threshold)
                        mat['alphaMaxLod'] = self.mask_limits[first]
                except FileNotFoundError:
                    warnings.warn('Missing external image, using material factor only')
                    ids.append(-1)
            if max(ids) >= 0:
                mat['gltfMaps'] = ids
                mat['normalScale'] = (maps[1] or {}).get('scale', 1)
                mat['occlusionStrength'] = (maps[3] or {}).get('strength', 1)
        if 'emissiveTexture' in spec and mat['emissionStrength'] > 0:
            idx = self.doc['textures'][spec['emissiveTexture']['index']]['source']
            name = f'emission{idx}.png'
            if name not in self.emission:
                self.emission[name] = self.image(idx)
            mat['emissionMap'] = name

    def write(self, dest, scene):
        for name, image in self.emission.items():
            image.save(dest/name)
        if not self.tiles:
            return
        width = max(max(t.width for t in self.tiles), int(sum(t.width*t.height for t in self.tiles)**.5))
        width = min(16384, (width+63)//64*64)
        rects = [None]*len(self.tiles)
        x = y = row = 0
        for i in sorted(range(len(self.tiles)), key=lambda j: -self.tiles[j].height):
            w, h = self.tiles[i].size
            if x+w > width:
                x, y, row = 0, y+row, 0
            if w > width or y+h > 16384:
                raise ValueError('Texture atlas exceeds 16384 per axis')
            rects[i] = [x, y, w, h]
            x += w
            row = max(row, h)
        image = Image.new('RGBA', (width, y+row))
        for tile, rect in zip(self.tiles, rects):
            image.paste(tile, tuple(rect[:2]))
        (dest/'pbr.rgba').write_bytes(image.tobytes())
        scene['gltfAtlas'] = dict(file='pbr.rgba', width=width, height=image.height,
                                  textures=self.textures, rects=rects)
