import unittest
import numpy as np
from tools.photo_lens import DATA, bundle, prescription
from tools.lens_profile import compile_profile


class PhotoLensTests(unittest.TestCase):
    def test_paraxial_and_reciprocal(self):
        for name in DATA:
            rows,m,s,k=prescription(name)
            self.assertAlmostEqual(np.linalg.det(m),1)
            self.assertAlmostEqual(np.linalg.inv(m)[0,0],m[1,1])
            self.assertLess(abs(-1/m[1,0]-50),.02)
            self.assertEqual(len(rows),10 if name=='sonnar' else 13)
            self.assertEqual(sum(r==0 for z,r,n in rows),1)
            np.testing.assert_allclose(np.prod([n for z,r,n in rows],axis=0),1)
            self.assertGreater(k/s[0,0],0)

    def test_focus_and_symmetry(self):
        for name in DATA:
            xy=np.array([[.0001,0],[-.0001,0],[0,.0001]])
            front,slope,w=bundle(name,0,.65,2,xy)
            np.testing.assert_allclose(w,1,atol=1e-7)
            np.testing.assert_allclose(front+650*slope,0,atol=1e-8)
            np.testing.assert_allclose(slope[0],-slope[1])
            np.testing.assert_allclose(slope[0],slope[2,::-1])

    def test_proposal_edges(self):
        # Sample beyond the shader proposal to catch near-axis and corner losses.
        grid=np.outer(np.linspace(1,1.6,41),np.exp(1j*np.arange(32)*np.pi/16)).ravel()
        for name in DATA:
            for f in (2,2.8,8):
                for h in (0,8,12,14,16):
                    for distance in (.5,1000):
                        for band in (0,2):
                            w=bundle(name,h,distance,f,np.c_[grid.real,grid.imag],band)[2]
                            self.assertFalse(np.any((w>0)&(abs(grid)>1.12+.23*(h/16)**4)),
                                             (name,f,h,distance,band))

    def test_profile(self):
        cam=dict(lens={'prescription':'gauss'},fNumber=2,focalLengthMm=50,focusDistance=.65)
        cfg=compile_profile(cam,'all')
        self.assertIn('#define LENS_PHOTO',cfg['defines'])
        for override in [dict(lens={'prescription':'unknown'}),dict(move={'fNumber':4}),
                         dict(focusDistance=.1),dict(fNumber=1.4)]:
            with self.assertRaises(ValueError):
                compile_profile(dict(cam,**override),'all')
