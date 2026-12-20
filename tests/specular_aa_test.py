"""Independent checks for the moment model and constants used by the GPU."""
from pathlib import Path
import re
import unittest

import numpy as np


def shader_bins():
    text = (Path(__file__).resolve().parents[1]/"shaders/examples/31_generic_path.hlsl").read_text()
    body = text.split("float D_convolved(",1)[1].split("\n}",1)[0]
    params = re.findall(r"float4\(([0-9., ]+)\)",body)
    scales,weights = (np.fromstring(v,sep=",") for v in params)
    return scales,weights


class SpecularAA(unittest.TestCase):
    def test_positive_mixture(self):
        # Approximate Exp(1) by conditional expectations, not midpoint bins.
        a = np.array([0,.10,.55,1.9])
        mass = np.exp(-a)
        weights = mass-np.r_[mass[1:],0]
        first = (a+1)*mass
        mean = (first-np.r_[first[1:],0])/weights
        scales,w = shader_bins()
        np.testing.assert_allclose(scales,1/mean,rtol=1e-7)
        np.testing.assert_allclose(w,weights,atol=1e-7)
        self.assertAlmostEqual(w.sum(),1)
        self.assertAlmostEqual((w/scales).sum(),1,places=6)

    def test_projected_density_integrates_to_one(self):
        # D(h) cos(theta) dOmega becomes a density over the slope plane.
        scales,w = shader_bins()
        radius = np.geomspace(1e-8,100,16000)[:,None]
        for alpha,v in [(1e-4,.0001),(.09,.002),(.6,.22)]:
            b = scales*alpha**2+v
            density = (np.exp(-radius**2/b)*(w/b)).sum(1)/np.pi
            integral = 2*np.pi*radius[:,0]*density
            area = ((integral[:-1]+integral[1:])*.5*np.diff(radius[:,0])).sum()
            self.assertAlmostEqual(area,1,places=5)

    def test_wave_projection_matches_tangent_matrix(self):
        rng = np.random.default_rng(80)
        for _ in range(80):
            n = rng.normal(size=3)
            n /= np.linalg.norm(n)
            tangent = np.linalg.svd(n[None,:])[2][1:].T
            axes = rng.normal(size=(2,7))
            cov = axes@axes.T*.01
            P = tangent[[0,2],:]*n[1]
            M = P.T@cov@P
            xz = n[[0,2]]
            tr = n[1]**2*(np.trace(cov)-xz@cov@xz)
            det = n[1]**6*np.linalg.det(cov)
            self.assertAlmostEqual(tr,np.trace(M))
            self.assertAlmostEqual(det,np.linalg.det(M))
            # Exponent of the elliptical Gaussian for a tangent displacement.
            q = rng.normal(size=2)
            b = .012
            v = P@q
            direct = q@np.linalg.solve(np.eye(2)*b+2*M,q)
            scalar = ((b+2*tr)*(q@q)-2*v@cov@v)/(b*b+2*b*tr+4*det)
            self.assertAlmostEqual(direct,scalar,places=8)

    def test_wave_variance_partition(self):
        rng = np.random.default_rng(4)
        A,fade,response = rng.random((3,256))
        original = A*A*(1-fade**2)/2
        added = A*A*fade**2*(1-response**2)/2
        resolved = (A*fade*response)**2/2
        np.testing.assert_allclose(original+added+resolved,.5*A*A)
        self.assertTrue((added>=0).all())


if __name__ == "__main__":
    unittest.main()
