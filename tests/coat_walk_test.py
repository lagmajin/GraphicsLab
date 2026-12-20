from pathlib import Path
import sys
import unittest
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]/"tools"))
from coat_energy import interface
from coat_walk import next_height, scatter, walk


class WalkTests(unittest.TestCase):
    def test_escape_probability(self):
        rng = np.random.default_rng(70)
        z = np.full(60000, .5)
        flight = next_height(.25, z, 1., rng)
        # Smith Lambda at alpha=1, mu=.5 is .5.
        self.assertAlmostEqual(np.mean(flight >= 0), .5, delta=.007)
        self.assertTrue((next_height(.25, -z, 1., rng) < np.log(.25)).all())

    def test_tir(self):
        ray = np.array([[np.sqrt(.75), 0., -.5]])
        out, cross = scatter(ray, np.array([[0., 0., 1.]]), np.array([1.5]), np.array([.99]))
        self.assertFalse(cross[0])
        np.testing.assert_allclose(out, ray*[1,1,-1])

    def test_smooth_and_pigment(self):
        p = walk(.001, 1., 32768, np.random.default_rng(3))
        self.assertAlmostEqual((p.base_hits == 0).mean(), .04, delta=.005)
        # Smooth air/resin Fresnel cosine average .091778 at eta=1.5.
        escape = (1-.091778)/2.25
        for rho in (.1,.35,.65,1.):
            expected = .04+.96*rho*escape/(1-rho*(1-escape))
            self.assertAlmostEqual(np.mean(rho**p.base_hits), expected, delta=.007)
        np.testing.assert_allclose(np.linalg.norm(p.direction,axis=1),1,atol=1e-10)
        self.assertTrue((p.direction[:,2]>0).all())

    def test_independent_first_collision(self):
        for rough in (.5, 1.):
            p = walk(rough,.35,32768,np.random.default_rng(7), independent=True)
            r, t = interface(rough,np.array([.35]),1/1.5)[0]
            one = p.first_order==1
            self.assertAlmostEqual(np.mean(one & (p.first_z>0)),r,delta=.008)
            self.assertAlmostEqual(np.mean(one & (p.first_z<0)),t,delta=.009)

    def test_depth_is_not_silently_clipped(self):
        with self.assertRaises(RuntimeError):
            walk(.5,1.,32,np.random.default_rng(0),limit=1)


if __name__ == "__main__":
    unittest.main()
