import unittest

import numpy as np

from slab import DT, GRAVITY, Slab, column, floor_contact, snow_params


class SlabTests(unittest.TestCase):
    def test_extrusion(self):
        xy = column(0)
        for depth in (1, 3, 6):
            xyz = column(depth)
            np.testing.assert_array_equal(xyz[:, :2], xy.repeat(2*depth, axis=0))
            self.assertAlmostEqual(len(xyz)/8, len(xy)/4*depth)

    def test_partition_and_moments(self):
        for depth in (0, 3):
            sim = Slab(depth)
            nodes, w, d = sim.stencil()
            self.assertTrue(nodes.min() >= 0 and nodes.max() < np.prod(sim.shape))
            np.testing.assert_allclose(w.sum(axis=1), 1)
            np.testing.assert_allclose(np.einsum('nk,nkj->nj', w, d), 0, atol=1e-12)
            second = np.einsum('nk,nki,nkj->nij', w, d, d)
            np.testing.assert_allclose(second, np.broadcast_to(.25*sim.eye, second.shape), atol=1e-12)

    def test_floor_is_isotropic(self):
        impact = np.array([[5., -1.25, 0], [3, -1.25, 4], [.1, -1.25, .2]])
        np.testing.assert_allclose(floor_contact(impact),
                                   [[4, 0, 0], [2.4, 0, 3.2], [0, 0, 0]])

    def test_free_fall(self):
        for depth in (0, 2):
            sim = Slab(depth)
            sim.x[:, 1] += 6
            sim.step()
            np.testing.assert_allclose(sim.v[:, 1], -DT*GRAVITY)
            np.testing.assert_allclose(sim.v[:, ::2], 0, atol=1e-12)
            self.assertAlmostEqual(sim.mass*len(sim.x), sim.grid_mass)

    def test_depth_response(self):
        sim = Slab(2)
        for _ in range(48):
            sim.step()
        self.assertGreater(np.ptp(sim.x[:, 2]), 1.5)
        self.assertGreater(np.max(np.abs(sim.v[:, 2])), .001)
        self.assertAlmostEqual(sim.x[:, 2].mean(), 16, places=6)
        self.assertTrue(np.all(sim.x[:, 1] >= 3))

    def test_snow_is_stress_free_under_rotation(self):
        c, s = np.cos(.4), np.sin(.4)
        rotations = {
            2: np.array([[c, -s], [s, c]]),
            3: np.array([[c, -s, 0], [s, c, 0], [0, 0, 1]]),
        }
        for depth, rotation in rotations.items():
            sim = Slab(0 if depth == 2 else 1, 'snow', snow_params('powder', 1.0))
            sim.B[:] = rotation
            np.testing.assert_allclose(sim.stress(), 0, atol=1e-5)

    def test_snow_clamps_compression_and_tension(self):
        for depth in (2, 3):
            sim = Slab(0 if depth == 2 else 1, 'snow', snow_params('powder', 1.0))
            diag = np.ones(depth)
            diag[0] = .9
            sim.B[:] = np.diag(diag)
            stress = sim.stress()
            np.testing.assert_allclose(np.diag(sim.B[0]), [.94] + [1]*(depth-1), atol=1e-6)
            np.testing.assert_allclose(np.diag(stress[0]),
                                       [-1.8048] + [-0.9024]*(depth-1), atol=1e-4)
            diag[0] = 1.1
            sim.B[:] = np.diag(diag)
            stress = sim.stress()
            np.testing.assert_allclose(np.diag(sim.B[0]), [1.02] + [1]*(depth-1), atol=1e-6)
            np.testing.assert_allclose(np.diag(stress[0]),
                                       [0.6528] + [0.3264]*(depth-1), atol=1e-4)

    def test_snow_free_fall_and_depth(self):
        sim = Slab(2, 'snow', snow_params('powder', 1.0))
        sim.x[:, 1] += 6
        sim.step()
        np.testing.assert_allclose(sim.v[:, 1], -DT*GRAVITY)
        np.testing.assert_allclose(sim.v[:, ::2], 0, atol=1e-12)
        self.assertAlmostEqual(sim.mass*len(sim.x), sim.grid_mass)
        sim = Slab(2, 'snow', snow_params('powder'))
        for _ in range(80):
            sim.step()
        self.assertTrue(np.isfinite(sim.x).all())
        self.assertAlmostEqual(sim.mass*len(sim.x), sim.grid_mass)
        self.assertAlmostEqual(sim.x[:, 2].mean(), 16, places=6)
        self.assertGreater(np.ptp(sim.x[:, 2]), 1.0)
        self.assertGreater(sim.x[:, 1].max(), 5)


if __name__ == '__main__':
    unittest.main()
