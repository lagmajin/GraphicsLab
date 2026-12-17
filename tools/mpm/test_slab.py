import unittest

import numpy as np

from slab import DT, GRAVITY, Slab, column, floor_contact


class SlabTests(unittest.TestCase):
    def test_extrusion(self):
        xy = column(0)
        for depth in (1, 3, 6):
            xyz = column(depth)
            stacks = xyz.reshape(len(xy), 2*depth, 3)
            np.testing.assert_allclose(stacks.mean(axis=1)[:, :2], xy)
            np.testing.assert_allclose(stacks.mean(axis=1)[:, 2], 16)
            self.assertTrue((np.diff(stacks[:, :, 2], axis=1) > 0).all())
            self.assertGreater(np.std(stacks[:, 0, 2]), .05)
            np.testing.assert_array_equal(column(depth), xyz)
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


if __name__ == '__main__':
    unittest.main()
