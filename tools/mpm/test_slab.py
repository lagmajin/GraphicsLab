import unittest

import numpy as np

from slab import DT, GRAVITY, Slab, column, floor_contact, settle, shear_return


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

    def test_rate_law(self):
        pressure = np.array([0., .002, .2, 1., 2.])[:, None]
        trial = np.array([0., .01, .5, 2., 12.])
        returned = shear_return(trial, pressure)
        excess = np.maximum(0., trial-returned)
        q = 10*DT*.279*np.sqrt(pressure)/.48
        ratio = np.divide(excess, excess+q, out=np.zeros_like(excess), where=excess+q>0)
        expected = np.minimum(trial, .61*pressure*(1+.38*ratio))
        np.testing.assert_allclose(returned, expected)

    def test_selective_damping(self):
        # Same slow drift, with and without support, then dilute and fast flow.
        v = np.array([[.001, 0.], [.001, 0.], [.001, 0.], [.1, 0.]])
        before = v.copy()
        before[1, 1] += GRAVITY*DT
        C = np.tile([[0., -.03], [.03, 0.]], (4, 1, 1))
        settle(before, v, C, np.array([1., 1., .05, 1.]))
        self.assertLess(v[0, 0], .001)
        self.assertLess(C[0, 1, 0], .03)
        np.testing.assert_allclose(v[1:, 0], [.001, .001, .1])
        np.testing.assert_allclose(C[1:3, 1, 0], .03)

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
