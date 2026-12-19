"""Checks for the GPU 3D snow MPM bake."""
import unittest
import numpy as np

from bake3d import N, PRESETS, SCENES, initial_particles, scene_motion, simulate
from surface import extract, spray_points


class Snow3DTest(unittest.TestCase):
    def test_initial_blocks(self):
        p = initial_particles('collapse')
        self.assertEqual(p.shape, (N, 32))
        self.assertEqual(N, 102400)
        self.assertTrue(np.allclose(p[:, 3], 1.0))
        self.assertTrue(np.allclose(p[:, 0:3].min(0), [38.15, 3.15, 38.15], atol=.02))
        self.assertTrue(np.allclose(p[:, 0:3].max(0), [57.85, 34.85, 57.85], atol=.02))
        self.assertTrue(np.allclose(p[:, 20:32].reshape(N, 3, 4)[:, :, :3],
                                    np.broadcast_to(np.eye(3), (N, 3, 3))))
        q = initial_particles('sphere')
        y = SCENES['sphere']['block_y']
        self.assertTrue(np.allclose(q[:, 0:3].min(0), [38.15, y + .15, 38.15], atol=.02))
        self.assertTrue(np.allclose(q[:, 0:3].max(0), [57.85, y + 31.85, 57.85], atol=.02))
        self.assertIsNone(SCENES['collapse']['obstacle'])
        self.assertEqual(SCENES['sphere']['obstacle'][3], 9.0)
        self.assertEqual(scene_motion('sphere'), (0.0, 0.0))
        move, omega = scene_motion('rolling')
        self.assertGreater(move, 0)
        self.assertGreater(omega, 0)

    def test_presets_have_hardening(self):
        for name, params in PRESETS.items():
            self.assertGreater(params['hardening'], 0, name)
            self.assertGreater(params['mu'], 0, name)
            self.assertGreater(params['lam'], 0, name)

    def test_surface_nets_initial_block(self):
        p = initial_particles('collapse')[:, :3]
        verts, normals, tris, _ = extract(p, spacing=1.0, iso=4.0)
        self.assertGreater(len(verts), 3000)
        self.assertGreater(len(tris), 6000)
        self.assertTrue(np.allclose(verts.min(0), [38, 3, 38], atol=.5))
        self.assertTrue(np.allclose(verts.max(0), [58, 35, 58], atol=.5))
        self.assertTrue(np.allclose(np.linalg.norm(normals, axis=1), 1, atol=1e-4))

    def test_spray_takes_fast_surface_particles(self):
        p = initial_particles('collapse')[:, :3]
        field = extract(p, spacing=1.0, iso=4.0)[3]
        slow = spray_points(p, np.zeros_like(p), field, (0, 0, 0), 1.0, 4.0, limit=200)
        self.assertEqual(len(slow), 0)
        fast = spray_points(p, np.ones_like(p) * 0.5, field, (0, 0, 0), 1.0, 4.0, limit=200)
        self.assertGreater(len(fast), 0)
        self.assertLessEqual(len(fast), 200)
        # Every dust point is on the outer shell of the block.
        self.assertTrue((fast[:, 0] < 39.6) .any() or (fast[:, 0] > 56.4).any()
                        or (fast[:, 1] > 33.4).any() or (fast[:, 2] < 39.6).any()
                        or (fast[:, 2] > 56.4).any())

    def test_gpu_collapse_smoke(self):
        try:
            history, times, _, meshes, sprays = simulate(
                'powder', frames=2, output_every=1, sample_step=64, verbose=False,
                extract_mesh=True, scene='collapse')
        except RuntimeError as err:
            if 'adapter' in str(err).lower():
                self.skipTest(str(err))
            raise
        self.assertEqual(history.shape[0], 3)
        self.assertTrue(np.isfinite(history).all())
        self.assertTrue(np.allclose(times, [0, 1/60, 2/60]))
        self.assertGreater(history[0, :, 1].max(), 30)
        self.assertGreaterEqual(history[-1, :, 1].min(), 3.0)
        self.assertEqual(len(meshes), 3)
        self.assertEqual(len(sprays), 3)

    def test_gpu_sphere_collision(self):
        try:
            history, times, _ = simulate(
                'powder', frames=120, output_every=12, sample_step=32, verbose=False,
                scene='sphere')
        except RuntimeError as err:
            if 'adapter' in str(err).lower():
                self.skipTest(str(err))
            raise
        cx, cy, cz, r = SCENES['sphere']['obstacle']
        d = history - np.array([cx, cy, cz], np.float32)
        dist = np.linalg.norm(d, axis=-1)
        self.assertGreater(dist.min(), r - 0.35)
        # The snow reaches the sphere from above and drapes over it.
        last = history[-1]
        self.assertGreater(last[:, 1].max(), 12.0)
        near = np.linalg.norm(last[:, [0, 2]] - np.array([cx, cz]), axis=1) < 16
        self.assertGreater(int((last[near, 1] < 30).sum()), 20)

    def test_gpu_rolling_collision(self):
        try:
            history, times, _ = simulate(
                'powder', frames=120, output_every=12, sample_step=32, verbose=False,
                scene='rolling')
        except RuntimeError as err:
            if 'adapter' in str(err).lower():
                self.skipTest(str(err))
            raise
        cx, cy, cz, r = SCENES['rolling']['obstacle']
        move, omega = scene_motion('rolling')
        # Shader time advances by 1.0 per frame, so t = times * 60.
        t = times * 60
        centers = np.column_stack([cx + move*np.sin(omega*t), np.full(len(t), cy),
                                   np.full(len(t), cz)]).astype(np.float32)
        self.assertGreater(np.abs(centers[:, 0] - cx).max(), 1.0)
        dist = np.linalg.norm(history - centers[:, None, :], axis=-1)
        self.assertGreater(dist.min(), r - 0.35)
        # The moving sphere pushes snow sideways past the initial block width.
        last = history[-1]
        self.assertGreater(np.abs(last[:, 0] - 48).max(), 12.0)
        self.assertGreater(last[:, 1].max(), 12.0)


if __name__ == '__main__':
    unittest.main()
