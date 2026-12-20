"""Analytic inverse-path motion and history validation."""
import sys
from pathlib import Path
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from hdr_sequence import np, temporal
from specular_motion import path_motion


def endpoint(dx=0., dy=0., key=7):
    y, x = np.indices((32, 48), dtype=np.float32)
    return np.stack((.02*(x+dx), .03*(y+dy), 1+.01*(x+dx), np.full_like(x,key)), axis=2)


class PathTests(unittest.TestCase):
    def test_subpixel_and_sign(self):
        a = path_motion(endpoint(1.25, -.375), endpoint())[5:-5, 5:-5]
        np.testing.assert_allclose(a[..., 0], 1.25, atol=1e-5)
        np.testing.assert_allclose(a[..., 1], -.375, atol=1e-5)
        np.testing.assert_allclose(a[..., 2], 1, atol=1e-5)

    def test_reject_crossings_and_degenerate(self):
        a = endpoint()
        for b in (endpoint(key=8), endpoint(key=-2), np.broadcast_to(endpoint(.1)[0,0],a.shape)):
            self.assertFalse((path_motion(a, b)[..., 2] > 0).any())
        b = endpoint()
        b[..., 2] += .4
        self.assertFalse((path_motion(a, b)[..., 2] > 0).any())
        self.assertFalse((path_motion(a, None)[..., 2] > 0).any())

    def test_stationary_fine_edge(self):
        a = endpoint(key=-1)
        a[:, 1, 3] = 7
        flow = path_motion(a, a)
        np.testing.assert_array_equal(flow[:, 1, 2], 1)
        np.testing.assert_array_equal(flow[..., :2], 0)

    def test_mirror_and_slab(self):
        # Normal incidence. Mirror virtual image at 3 m, mirror surface at 1 m.
        # A 0.6 m slab with IOR 1.5 shortens the apparent depth by 0.2 m.
        y, x = np.indices((32, 48), dtype=np.float32)
        for slab, depth in ((False, 3.), (True, 2.8)):
            sx, sy = (x-24)/600, (y-16)/600
            scale = 3.
            if slab:
                scale = 2.4 + .6 / np.sqrt(1.5**2 + (1.5**2-1)*(sx*sx+sy*sy))
            prev = np.stack((sx*scale, sy*scale, x*0+3, x*0+9), axis=2)
            now = prev.copy()
            now[..., 0] += .005
            dx, dy, quality = path_motion(now, prev)[16, 24]
            self.assertAlmostEqual(float(dx), 600*.005/depth, places=4)
            self.assertAlmostEqual(float(dy), 0, places=5)
            self.assertGreater(quality, .99)

    def test_ordinary_and_disoccluded(self):
        a = np.ones((32,48,3),np.float32)
        b = a + .04
        field = path_motion(endpoint(key=-1), None)
        np.testing.assert_array_equal(temporal(a,b,b), temporal(a,b,b,path=field,previous_path=field))
        reject = path_motion(endpoint(), None)
        for current, previous in ((field,reject),(reject,field)):
            np.testing.assert_array_equal(temporal(a,b,b,path=current,previous_path=previous), a)

    def test_invalid_planes(self):
        for key in (0,-3,1.5,np.nan):
            with self.assertRaises(ValueError):
                path_motion(endpoint(key=key), None)


if __name__ == "__main__":
    unittest.main()
