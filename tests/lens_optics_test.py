"""Reference checks for the analytic GPU pupil and projection model."""
import math
import unittest
import numpy as np
from tools.lens_profile import compile_profile


class LensTests(unittest.TestCase):
    def test_limits(self):
        camera = dict(focalLengthMm=65, focusDistance=.8)
        for lens in [dict(blades=3.5), dict(blades=True), dict(coma=float('nan')),
                     dict(distortion=-.13), dict(barrelRadiusMm=0), dict(typo=1)]:
            with self.assertRaises(ValueError):
                compile_profile(dict(camera, lens=lens), 'all')
        with self.assertRaises(ValueError):
            compile_profile(dict(camera, move=dict(focusDistance=.06)), 'breathing')
        p = compile_profile(camera, 'Iris,barrel')
        self.assertEqual(p['effects'], ['iris','barrel'])
        self.assertNotIn('#define LENS_CHROMATIC', p['defines'])

    def test_stop_overlap(self):
        theta = (np.arange(65536)+.5)*2*math.pi/65536
        for d in [0, .5, 1, 1.5, 2, 3]:
            b = d*np.cos(theta)
            root = np.sqrt(np.maximum(0, b*b-(d*d-1)))
            w = np.clip(b+root,0,1)**2 - np.clip(b-root,0,1)**2
            area = 0 if d>=2 else (2*math.acos(d/2)-.5*d*math.sqrt(4-d*d))/math.pi
            self.assertAlmostEqual(w.mean(), area, places=5)

    def test_radial_inverse(self):
        for k in [-.12, 0, .12]:
            r = np.linspace(0,1,257,dtype=np.float32)
            y = r*(1+k*r*r)
            scale = np.ones_like(r)
            for _ in range(5):
                t = k*y*y*scale*scale
                scale -= (scale*(1+t)-1)/(1+3*t)
            np.testing.assert_allclose(y*scale, r, atol=3e-7)
