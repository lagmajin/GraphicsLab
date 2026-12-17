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
    def test_quiet_contact(self):
        from pathlib import Path
        from wgpu.utils.compute import compute_with_buffers

        # Only a loaded, dense, slowly drifting patch should be damped.
        shader = Path(__file__).with_name('sand.wgsl').read_text() + """
        @group(0) @binding(6) var<storage,read> cases: array<vec4f>;
        @group(0) @binding(7) var<storage,read_write> result: array<f32>;
        @compute @workgroup_size(1)
        fn main(@builtin(global_invocation_id) id: vec3u) {
            let c = cases[id.x];
            result[id.x] = quietContact(c.x,c.y,vec2f(c.z,0),mat2x2f(0,c.w,0,0));
        }
        """
        cases = np.array([(1, 2, .002, 0), (0, 2, .002, 0), (1, .2, .002, 0),
                          (1, 2, .09, 0), (1, 2, .002, .03)], np.float32)
        out = compute_with_buffers({6: cases}, {7: (len(cases), 'f')}, shader, n=len(cases))
        np.testing.assert_allclose(out[7], [1, 0, 0, 0, 0])

    @unittest.skipUnless(GPU, 'pass --gpu to run WebGPU')
    def test_shear_return(self):
        from pathlib import Path
        from wgpu.utils.compute import compute_with_buffers

        # Exercise the actual shader, checking the implicit flow law
        # independently of the quadratic used to solve it.
        shader = Path(__file__).with_name('sand.wgsl').read_text() + """
        @group(0) @binding(6) var<storage,read> cases: array<vec2f>;
        @group(0) @binding(7) var<storage,read_write> result: array<f32>;
        @compute @workgroup_size(1)
        fn main(@builtin(global_invocation_id) id: vec3u) {
            result[id.x] = returnShear(cases[id.x].x, cases[id.x].y, cfg_cohesion);
        }
        """
        cases = np.array([(t, p) for p in (0., .001, .07, .2, 2.)
                          for t in (0., .0001, .01, .1, 1., 8.)], np.float32)
        for cohesion in (0., .09):
            out = compute_with_buffers({6: cases}, {7: (len(cases), 'f')}, shader,
                                       constants={'cfg_cohesion': cohesion}, n=len(cases))
            for (trial, pressure), tau in zip(cases.tolist(), out[7]):
                u = np.clip((pressure-.012)/(.14-.012), 0., 1.)
                static = .61*(.61+.39*u*u*(3-2*u))
                rate = max(0., trial-tau)/(10*.125)
                inertial = .48*rate/np.sqrt(pressure) if pressure else 0.
                mu = static + .38*.61*inertial/(.279+inertial)
                self.assertAlmostEqual(tau, min(trial, cohesion+mu*pressure), delta=2e-6)

    @unittest.skipUnless(GPU, 'pass --gpu to run WebGPU')
    def test_pipelines(self):
        for scene in SCENES:
            for material in MATERIALS:
                with self.subTest(scene=scene, material=material):
                    _, settings, _ = options(['--scene', scene, '--material', material])
                    first, second = islice(simulate(scene, settings), 2)
                    self.assertGreaterEqual(len(second), len(first))
                    self.assertLess(second[:,3].mean(), 0)


    @unittest.skipUnless(GPU, 'pass --gpu to run WebGPU')
    def test_shore(self):
        from scenes import defaults
        water = np.zeros((3, 240), np.float32)
        water[1, :120] = 4
        settings = dict(defaults('dry'), radius=0.)
        dry, flooded, drained = islice(simulate('column', settings, shore=water), 3)
        self.assertFalse(dry[1].any())
        self.assertGreater(flooded[1].max(), 0.)
        self.assertFalse(flooded[1][flooded[0][:, 0] > 121].any())
        self.assertGreater(drained[1].max(), 0.)
        self.assertLess(drained[1].max(), flooded[1].max())


if __name__ == '__main__':
    unittest.main()
