"""Exercise both glTF containers and the layer factors without a GPU."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
try:
    import trimesh
    from import_gltf import convert, factors
except ModuleNotFoundError as exc:
    if exc.name not in ('trimesh', 'PIL'):
        raise
    trimesh = None


@unittest.skipIf(trimesh is None, 'requires trimesh and Pillow')
class MaterialImport(unittest.TestCase):
    def test_defaults(self):
        m = factors({})
        self.assertEqual((m['metal'], m['rough'], m['emissionStrength'], m['clearcoat']), (1, 1, 0, 0))

    def test_pbr(self):
        m = factors({'pbrMetallicRoughness': {'baseColorFactor': [.2,.3,.4,1], 'metallicFactor': 0},
                     'extensions': {'KHR_materials_diffuse_transmission': {'diffuseTransmissionFactor': .65},
                                    'KHR_materials_ior': {'ior': 1.42}}})
        self.assertEqual(m['albedo'], [.2,.3,.4])
        self.assertEqual((m['metal'], m['leafTransmission'], m['ior']), (0, .65, 1.42))

    def test_instances_and_material_indices(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            scene = trimesh.Scene()
            for j in range(2):
                box = trimesh.creation.box()
                box.visual = trimesh.visual.TextureVisuals(material=trimesh.visual.material.PBRMaterial(
                    name='duplicate', metallicFactor=j, roughnessFactor=.4))
                scene.add_geometry(box, transform=trimesh.transformations.translation_matrix([4*j, 0, 0]))

            def layers(doc):
                for i, m in enumerate(doc['materials']):
                    m['extensions'] = {'KHR_materials_clearcoat': {'clearcoatFactor': .3 + .5*i,
                                                                    'clearcoatRoughnessFactor': .16}}

            io = trimesh.exchange.gltf
            for name, files in [('glb', {'model.glb':io.export_glb(scene, tree_postprocessor=layers)}),
                                ('gltf', io.export_gltf(scene, tree_postprocessor=layers))]:
                for filename, data in files.items():
                    (root / filename).write_bytes(data)
                path = convert(root / ('model.' + name), root / name)
                result = json.loads(path.read_text())
                self.assertEqual(sorted(m['clearcoat'] for m in result['materials'].values()), [.3, .8])
                self.assertEqual(result['camera']['target'], [2, 0, 0])
                centers = [trimesh.load_scene(path.parent / o['asset']).bounds.mean(0)[0]
                           for o in result['objects']]
                self.assertEqual(sorted(centers), [0, 4])
                with self.assertRaises(FileExistsError):
                    convert(root / ('model.' + name), root / name)

    def test_mips_are_linear_and_preserve_data_alpha(self):
        from PIL import Image
        from gltf_atlas import mip_chain
        tex = Image.new('RGBA', (2, 1))
        tex.putdata([(0,0,0,0), (255,255,255,255)])
        self.assertEqual(list(mip_chain(tex, True))[-1].getpixel((0,0)), (188,188,188,128))
        self.assertEqual(list(mip_chain(tex, False))[-1].getpixel((0,0)), (128,128,128,128))

    def test_embedded_material_and_uv(self):
        import numpy as np
        from make_pbr_sample import sample
        with TemporaryDirectory() as temp:
            root = Path(temp)
            src = root/'fixture.glb'
            sample(src)
            path = convert(src, root/'scene')
            scene = json.loads(path.read_text())
            mat = scene['materials']['part0']
            self.assertEqual(mat['gltfMaps'][:4], [0,1,2,2])
            atlas = scene['gltfAtlas']
            self.assertEqual(len(atlas['textures']), 3)
            self.assertEqual(len(atlas['rects']), 30)
            self.assertEqual((path.parent/atlas['file']).stat().st_size,
                             atlas['width']*atlas['height']*4)
            covered = np.zeros((atlas['height'], atlas['width']), dtype=bool)
            for x,y,w,h in atlas['rects']:
                tile = covered[y:y+h, x:x+w]
                self.assertEqual(tile.size, w*h)
                self.assertFalse(tile.any())
                tile[:] = True
            mesh = json.loads((path.parent/'part0.gltf').read_text())
            uv = mesh['meshes'][0]['primitives'][0]['attributes']['TEXCOORD_0']
            accessor = mesh['accessors'][uv]
            view = mesh['bufferViews'][accessor['bufferView']]
            data = np.fromfile(path.parent/'part0.bin', dtype='<f4', offset=view['byteOffset'])
            self.assertEqual(data.size, 2*accessor['count'])
            np.testing.assert_allclose(data[:4], [0,0,.05,0], atol=1e-6)
            np.testing.assert_allclose(data[-2:], [2,1], atol=1e-6)

    def test_mask_alpha_and_default_cutoff(self):
        mask = factors({'alphaMode':'MASK', 'pbrMetallicRoughness':{'baseColorFactor':[.5,.4,.3,.75]}})
        self.assertEqual((mask['alphaFactor'], mask['alphaCutoff']), (.75, .5))
        self.assertEqual(factors({'alphaMode':'MASK', 'alphaCutoff':0})['alphaCutoff'], 0)
        self.assertNotIn('alphaCutoff', factors({'alphaMode':'OPAQUE', 'alphaCutoff':.7}))

    def test_mask_texture_round_trip(self):
        import numpy as np
        from outdoor_detail import understory
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root/'leaves.glb'
            mesh = understory()
            src.write_bytes(trimesh.exchange.gltf.export_glb(mesh.scene()))
            dest = root/'converted'
            scene = json.loads(convert(src,dest).read_text())
            mat = scene['materials']['part0']
            self.assertEqual(mat['alphaCutoff'], .5)
            desc = scene['gltfAtlas']
            image = np.fromfile(dest/desc['file'], np.uint8).reshape(-1,desc['width'],4)
            x,y,w,h = desc['rects'][desc['textures'][mat['gltfMaps'][0]][0]]
            alpha = image[y:y+h,x:x+w,3]
            np.testing.assert_array_equal(alpha, np.asarray(mesh.visual.material.baseColorTexture)[:,:,3])
            self.assertEqual(set(np.unique(alpha)), {0,255})
            with self.assertRaisesRegex(ValueError,'MASK'):
                convert(src,root/'legacy',colors=8)

    def test_mask_coverage_mips(self):
        import numpy as np
        from PIL import Image
        from gltf_atlas import coverage_mips, mip_chain, mask_limit
        # One 2x2 block passes at 3/4 and another two are half covered.
        a = np.array([[255,255,255,0],[255,0,255,0],[255,0,0,0],[255,0,0,0]], np.uint8)
        img = Image.new('RGBA', (4,4), (15,98,35,255))
        img.putalpha(Image.fromarray(a))
        levels = list(coverage_mips(img,True,.5))
        ordinary = list(mip_chain(img,True))
        target = np.mean(a>=128)
        for old, new in zip(ordinary, levels):
            np.testing.assert_array_equal(np.asarray(old)[...,:3], np.asarray(new)[...,:3])
            error = lambda im: abs(np.mean(np.asarray(im)[...,3]>=128)-target)
            self.assertLessEqual(error(new),error(old))
        self.assertLess(error(levels[1]),error(ordinary[1]))
        self.assertLess(mask_limit(levels,.5), len(levels)-1)
        for t in (0,1.1,None):
            for x,y in zip(coverage_mips(img,True,t),ordinary):
                np.testing.assert_array_equal(np.asarray(x),np.asarray(y))

    def test_mask_cutoff_cache(self):
        from gltf_atlas import Atlas
        import numpy as np
        from PIL import Image
        with TemporaryDirectory() as d:
            root = Path(d)
            img = Image.new('RGBA',(4,4),(32,64,10,200))
            img.save(root/'leaf.png')
            src = root/'scene.gltf'
            src.write_text(json.dumps(dict(images=[dict(uri='leaf.png')],textures=[dict(source=0)])))
            atlas = Atlas(src)
            info = {'index':0}
            spec = {'pbrMetallicRoughness':{'baseColorTexture':info}}
            mats = [dict(alphaCutoff=c,alphaFactor=f) for c,f in ((.5,1),(.25,.5),(.5,.75))]
            for m in mats:
                atlas.bind(spec,m)
            self.assertEqual(mats[0]['gltfMaps'],mats[1]['gltfMaps'])
            self.assertNotEqual(mats[0]['gltfMaps'],mats[2]['gltfMaps'])
            self.assertEqual(len(atlas.tiles),6)
