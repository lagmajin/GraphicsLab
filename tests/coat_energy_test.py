from pathlib import Path
import sys
import unittest
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from coat_energy import interface


class CoatEnergyTests(unittest.TestCase):
    def test_smooth_limit_and_internal_reflection(self):
        external = interface(0, np.array([1.]), 1/1.5, 4096)
        np.testing.assert_allclose(external[0], [.04, .96], atol=1e-5)
        internal = interface(0, np.array([.5]), 1.5, 4096)
        np.testing.assert_allclose(internal[0], [1., 0.], atol=1e-5)

    def test_reciprocity_and_completion(self):
        # Independent inner-side transmission should reproduce the
        # escape probability computed from external projected measure.
        mu = (np.arange(128)+.5)/128
        for rough in (.25, .65, 1.):
            r, t = interface(rough, mu, 1/1.5, 4096).T
            ri, ti = interface(rough, mu, 1.5, 4096).T
            avg = lambda x: np.mean(2*mu*x)
            self.assertAlmostEqual(avg(t)/2.25, avg(ti), delta=.0015)
            d = 1-r-t
            di = 1-avg(ri)-avg(t)/2.25
            p = 2.25*di/(avg(d)+2.25*di)
            self.assertTrue(0 <= p <= 1)
            self.assertAlmostEqual(avg(t+d*p)/2.25 + avg(ri)+di*p, 1)
            np.testing.assert_allclose(r+d*(1-p)+t+d*p, 1)

    def test_table(self):
        text = (ROOT/"shaders/lib/coat_energy_table.hlsli").read_text()
        table = np.array([[float(v) for v in line.split("(")[1].split(")")[0].split(",")]
                          for line in text.splitlines() if line.startswith("  float4(")]).reshape(33,33,4)
        self.assertTrue(np.all((table>=0) & (table<=1)))
        self.assertLessEqual(np.max(table[:,:,0]+table[:,:,1]), 1.000001)
        np.testing.assert_allclose(table[-1,::8,:2], interface(1, np.linspace(0,1,5)**2, 1/1.5), atol=1e-7)


if __name__ == "__main__":
    unittest.main()
