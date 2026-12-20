import math
import unittest
import numpy as np
from tools.photo_lens import prescription


class ForwardGhostTest(unittest.TestCase):
    def test_small_sphere_solid_angle(self):
        for x in (1e-12,1e-8,.05,.9):
            span=x/(1+math.sqrt(1-x))
            self.assertAlmostEqual(span*(2-span)/x,1)
        x=np.float32(1e-9)
        self.assertEqual(np.float32(1)-np.sqrt(np.float32(1)-x),0.)
        self.assertGreater(x/(1+np.sqrt(np.float32(1)-x)),0.)

    def test_paraxial_flux_normalization(self):
        # Air-to-air transfer has determinant 1. With no clipping and at
        # infinity the projected exit-pupil solid angle is pi*(R/f)^2.
        for name in ('gauss','sonnar'):
            _,m,s,k=prescription(name)
            gap=-m[1,1]/m[1,0]
            ep=s[0,1]/s[0,0]
            self.assertAlmostEqual((k/s[0,0])/(gap+ep),-m[1,0],places=10)

    def test_mirrored_tent(self):
        for r in range(1,6):
            n=17
            x=np.arange(n)
            mat=np.zeros((n,n))
            for offset in range(-r,r+1):
                q=x+offset
                q=np.maximum(q,-1-q)
                q=np.minimum(q,2*n-1-q)
                mat[x,q]+=(r+1-abs(offset))/(r+1)**2
            np.testing.assert_allclose(mat.sum(axis=1),1)
            np.testing.assert_allclose(mat.sum(axis=0),1)
