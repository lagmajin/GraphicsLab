"""Independent checks of the cone and competing directional PDFs."""
import math
import unittest
import numpy as np


class SphereLightTests(unittest.TestCase):
    def test_small_cone_precision(self):
        s2 = np.float32(1e-8)
        c = np.sqrt(np.float32(1) - s2)
        self.assertEqual(np.float32(1) - c, 0)
        span = s2 / (np.float32(1) + c)
        self.assertAlmostEqual(float(span) / 5e-9, 1, places=6)

    def test_lambert_sphere_mis(self):
        # Axis aligned with the normal, unit radiance and unit reflectance.
        # Irradiance / pi is the projected solid angle / pi = (r/d)^2.
        t = (np.arange(20000) + .5) / 20000
        for ratio in (.01, .2, .95):
            s2 = ratio**2
            span = s2 / (1 + math.sqrt(1-s2))
            light = 1 / (2*math.pi*span)
            cosine = 1 - span*t
            diffuse = cosine / math.pi
            direct = np.mean(diffuse/light * light**2/(light**2 + diffuse**2))
            # Conditional cosine samples inside the cone; probability of hit is s2.
            pdf = np.sqrt(1 - s2*t) / math.pi
            continuation = s2 * np.mean(pdf**2/(light**2 + pdf**2))
            self.assertAlmostEqual(direct + continuation, s2, places=9)

    def test_outgoing_half_vector(self):
        n = np.array([0., 1., 0.])
        rd = np.array([.6, -.8, 0.])
        reflected = rd - 2 * rd.dot(n) * n
        half = reflected - rd
        np.testing.assert_allclose(half / np.linalg.norm(half), n)
        self.assertGreater((-rd).dot(n), 0)


if __name__ == "__main__":
    unittest.main()
