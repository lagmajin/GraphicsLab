"""Run with python tools/mpm/test_scenes.py. GPU smoke tests use --gpu."""
import contextlib
import io
import sys
import unittest
from itertools import islice
import numpy as np
from bake import CAPACITY, feed, simulate
from scenes import MATERIALS, SCENES, options

GPU = '--gpu' in sys.argv
if GPU:
    sys.argv.remove('--gpu')


class SceneTests(unittest.TestCase):
    def test_presets(self):
        names = set()
        for scene in SCENES:
            for material, params in MATERIALS.items():
                _, settings, path = options(['--scene', scene, '--material', material])
                self.assertEqual(tuple(settings.values())[:3], params)
                self.assertEqual(settings['radius'] > 0, scene == 'dome')
                names.add(path.stem)
        self.assertEqual(len(names), len(SCENES)*len(MATERIALS))
        self.assertEqual(options([])[2].stem, 'studio')

    def test_bounds(self):
        for args in (['--radius','30'], ['--gravity','nan'], ['--name','../foo'],
                     ['--cohesion','-1'], ['--scene','dome','--radius','37']):
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                options(args)

    def test_metered_flow(self):
        for scene, total in [('pour', 8724), ('dome', 8724), ('jets', 8876)]:
            rng = np.random.default_rng(731)
            count = 0
            for frame in range(350):
                p = feed(frame, rng, scene)
                count += len(p)
                self.assertLess(abs(count - (frame+1)*total/350), 2)
                np.testing.assert_allclose(p[:, 2:4].mean(axis=0), [0, -0.8], atol=1e-6)
                self.assertGreater(np.std(p[:, 2]), 0.01)
                self.assertGreater(np.std(p[:, 3]), 0.01)
            self.assertEqual(count, total)

    def test_source(self):
        for scene in SCENES:
            rng = np.random.default_rng(731)
            emitted = np.concatenate([feed(frame,rng,scene) for frame in range(350)])
            self.assertTrue(0 < len(emitted) <= CAPACITY)
            self.assertTrue(np.all(emitted[:, [8,11]] == 1))
            if scene == 'column':
                self.assertEqual(len(emitted), 8192)
                self.assertTrue(np.all(emitted[:, 2:4] == 0))
            if scene == 'jets':
                self.assertTrue(np.all((emitted[:,0]-120)*emitted[:,2] < 0))

    @unittest.skipUnless(GPU, 'pass --gpu to run WebGPU')
    def test_pipelines(self):
        for scene in SCENES:
            for material in MATERIALS:
                with self.subTest(scene=scene, material=material):
                    _, settings, _ = options(['--scene', scene, '--material', material])
                    first, second = islice(simulate(scene, settings), 2)
                    self.assertGreaterEqual(len(second), len(first))
                    self.assertLess(second[:,3].mean(), 0)


if __name__ == '__main__':
    unittest.main()
