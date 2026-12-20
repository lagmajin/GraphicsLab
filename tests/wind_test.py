"""Regression coverage for bounded wind deformation and static fallback."""
from pathlib import Path
import json
import shutil
import struct
import subprocess
import tempfile
import unittest

import numpy as np

ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which('pwsh'), 'scene compiler requires pwsh')
class WindTests(unittest.TestCase):
    def test_wind_bounds_and_no_motion_control(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            scene = json.loads((ROOT/'scenes/cc0_forest.json').read_text())
            # Two triangles fit in one BVH leaf. Use an existing UV quad.
            for ext in ('gltf','bin'):
                name = 'asphalt.' + ext
                shutil.copyfile(ROOT/'scenes/assets/cc0/outdoors'/name, folder/name)
            scene.pop('gltfAtlas')
            scene['environment']['importanceSampling'] = False
            scene['materials'] = {'plant': dict(scene['materials']['ground'],windAmplitude=.25,windUseUV=True)}
            scene['objects'] = [scene['objects'][0],dict(name='card',type='mesh',asset='asphalt.gltf',material='plant')]
            scene['objects'][0]['material'] = 'plant'
            def compile_scene():
                src, dest = folder/'test.json', folder/'out.hlsl'
                src.write_text(json.dumps(scene))
                subprocess.run(['pwsh','-NoProfile','-File',str(ROOT/'tools/gen_scene.ps1'),
                                '-Scene',str(src),'-Out',str(dest)],check=True,capture_output=True)
                raw = dest.with_suffix('.bin').read_bytes()
                n, nodes = struct.unpack_from('<II',raw,8)
                self.assertEqual((n,nodes),(2,1))
                return dest.read_text(), np.frombuffer(raw,'<f4',8,16+n*160).reshape(2,4)[:,:3]
            header, swept = compile_scene()
            self.assertIn('#define WIND_MOTION', header)
            scene['wind']['motionVectors'] = False
            header, control = compile_scene()
            self.assertIn('#define WIND_DEFORMATION',header)
            self.assertNotIn('#define WIND_MOTION',header)
            np.testing.assert_array_equal(control, swept)
            scene['wind']['enabled'] = False
            header, rest = compile_scene()
            self.assertNotIn('#define WIND_DEFORMATION',header)
            np.testing.assert_allclose(swept-rest,[[-.2501,0,-.2501],[.2501,0,.2501]],atol=1e-5)
