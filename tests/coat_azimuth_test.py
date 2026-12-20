from pathlib import Path
import sys
import unittest
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT/"tools"))
from bake_coat_azimuth import fit


class CoatAzimuthTests(unittest.TestCase):
    def test_recover_separable_moment(self):
        mu = (np.arange(16)+.5)/16
        counts = 1000*(1-.7*mu)
        u = np.sqrt(.65*(1-mu**2)/(1-.4*mu**2))
        moments = counts*u*np.average(u, weights=counts*mu)
        np.testing.assert_allclose(fit(mu, counts, moments), [.65,.4], atol=.003)

    def test_phase(self):
        lines = (ROOT/"shaders/lib/coat_phase.hlsli").read_text().splitlines()
        table = np.array([list(map(float,line.split("(")[1].split(")")[0].split(",")))
                          for line in lines if line.startswith("  float2(")],dtype=np.float32)
        self.assertEqual(table.shape,(16,2))
        self.assertTrue(np.all((table[:,0]>=0)&(table[:,0]<=.99)&(table[:,1]<1)))
        mu = np.array([0,.001,.2,.7,.99999,1],dtype=np.float32)
        cos = np.cos(np.arange(8192)*np.pi/4096).astype(np.float32)
        for a,b in np.vstack([table,(table[1:]+table[:-1])/2]):
            d = 1-b*mu*mu
            k = a/np.sqrt(np.outer(d,d))
            ss = np.outer(1-mu*mu,1-mu*mu)
            q2 = k*k*ss
            dot = np.sqrt(ss)[...,None]*cos
            f = (1-q2[...,None])/np.maximum((1+q2)[...,None]+2*k[...,None]*dot,1e-4)
            self.assertTrue(np.all(f>0))
            np.testing.assert_allclose(f,f.swapaxes(0,1))
            np.testing.assert_allclose(f[-1],1)
            np.testing.assert_allclose(f.mean(-1),1,atol=.001)
            np.testing.assert_allclose((f*cos).mean(-1),-np.sqrt(q2),atol=.001)
