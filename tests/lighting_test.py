"""Lighting specialization and paired comparison regression checks."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'tools'))
from compare_lighting import compare, np
from compare_sequences import cv


class LightingTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('pwsh'), 'scene compiler requires pwsh')
    def test_photon_specialization(self):
        with TemporaryDirectory() as tmp:
            path = Path(tmp)/'generated.hlsl'
            for scene, skip in [('sphere_lights', True), ('caustic_test', False)]:
                subprocess.run(['pwsh','-NoProfile','-File',str(ROOT/'tools/gen_scene.ps1'),
                                '-Scene',str(ROOT/'scenes'/(scene+'.json')), '-Out',str(path)],
                               check=True, capture_output=True)
                self.assertEqual('#define NO_DIELECTRIC_PATHS' in path.read_text(),skip)

    def test_raw_pair_and_reference(self):
        with TemporaryDirectory() as tmp:
            folders = [Path(tmp)/s for s in ('ref','legacy','pruned')]
            for i,folder in enumerate(folders):
                (folder/'raw').mkdir(parents=True)
                run = dict(scene='test',backend='DX12',integrator='mis',fps=24,linear=True,
                           start=0,width=4,height=2,frames=2,seed=int(i>0),samples=4 if i else 32,
                           lightingMode=folder.name,skipCausticPhotons=i==2,indirectOnly=True,
                           rawOutputIntervalMs=3,renderProcessMs=10)
                (folder/'run.json').write_text(json.dumps(run))
                (folder/'scene.json').write_text('{}')
                for frame in range(2):
                    a = np.full((2,4,3),frame+.5,np.float32)
                    self.assertTrue(cv.imwrite(str(folder/'raw'/f'frame_{frame:06}.exr'),a))
            result = compare(folders[0],folders[1:])
            self.assertEqual(result['results'][1]['max_difference_from_legacy'],0)
            self.assertEqual(result['results'][0]['delta_log_mae'],0)
            run['indirectOnly'] = False
            (folders[2]/'run.json').write_text(json.dumps(run))
            with self.assertRaises(ValueError):
                compare(folders[0],folders[1:])
