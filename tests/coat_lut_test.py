import sys
from pathlib import Path
import unittest
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from bake_coat_walk import GRID, average, single
from coat_walk import walk


class WalkLutTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        lines = (ROOT/"shaders/lib/coat_walk_table.hlsli").read_text().splitlines()
        cls.lut = np.array([[float(v) for v in line.split("(")[1].split(")")[0].split(",")]
                            for line in lines if line.startswith("  float4(")]).reshape(16,33,4)

    def test_flight_termination(self):
        paths = walk(1., .35, 8192, np.random.default_rng(102), interface_only=True)
        self.assertTrue(np.all(paths.first_order==paths.collisions))
        self.assertTrue(np.all(paths.first_order>=1))
        self.assertTrue(np.all((np.abs(paths.first_z)>0) & (np.abs(paths.first_z)<=1)))
        self.assertTrue(np.all(paths.base_hits==0))

    def test_energy_and_reciprocity(self):
        self.assertTrue(np.all((self.lut>=0) & (self.lut<=1)))
        # Includes interpolated rows, where the same reciprocal normalization
        # must hold as on the original grid.
        for row in list(self.lut)+list(.5*(self.lut[1:]+self.lut[:-1])):
            t, d, mean, internal = row.T
            np.testing.assert_allclose(average(t)/2.25+internal, 1, atol=2e-7)
            np.testing.assert_allclose(average(d), mean, atol=1e-9)
            f = np.outer(d,d)/mean + np.outer(t,t)/(2.25*(1-internal))
            np.testing.assert_allclose(f,f.T)
            np.testing.assert_allclose([average(x) for x in f], d+t, atol=2e-7)

    def test_normal_incidence_and_correlated_single_scatter(self):
        for i in (0, 7, 15):
            r = (i+1)/16
            first = single(r, np.maximum(1.e-5, GRID**2))
            t,d = self.lut[i,:,:2].T
            np.testing.assert_allclose(t+d+first, 1, atol=2e-7)
            paths = walk(r,1.,32768,np.random.default_rng(66),interface_only=True)
            self.assertAlmostEqual(1-t[-1],(paths.first_z>0).mean(),delta=.005)


if __name__ == "__main__":
    unittest.main()
