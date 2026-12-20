from pathlib import Path
import sys
import unittest

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from ggx_energy import integrate


class EnergyTests(unittest.TestCase):
    def setUp(self):
        lines = (ROOT / "shaders/lib/ggx_energy_table.hlsli").read_text().splitlines()
        self.lut = np.array([[float(x) for x in line.split("(")[1].split(")")[0].split(",")]
                             for line in lines if line.startswith("  float4(")]).reshape(33,33,4)

    def test_limits(self):
        self.assertTrue(np.all((self.lut >= 0) & (self.lut <= 1)))
        self.assertTrue(np.all(self.lut[:,:,1] <= self.lut[:,:,0]))
        self.assertAlmostEqual(self.lut[-1,-1,0], 1-np.log(2), places=5)
        self.assertAlmostEqual(self.lut[0,-1,1], .04, places=5)
        np.testing.assert_allclose(self.lut[16,::8,:2],
                                   integrate(.5, np.linspace(0,1,5)**2), atol=2e-7)

    def test_reciprocal_completion(self):
        # Integrate the tabulated separable lobe; no assumptions about
        # agreement between its angular shape and a microsurface random walk.
        t = np.linspace(0,1,33)
        u = (np.arange(4096)+.5)/4096
        for row in self.lut:
            for col in (0,1):
                d = 1-row[:,col]
                mean = row[0,2] if col == 0 else 1-row[0,3]
                if mean < 1e-10:
                    continue
                kernel = np.outer(d,d)/mean
                np.testing.assert_allclose(kernel,kernel.T)
                returned = np.mean(4*u**3*np.interp(u,t,d))
                np.testing.assert_allclose(1-d+d*returned/mean,1,atol=2e-5)


if __name__ == "__main__":
    unittest.main()
