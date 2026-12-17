import unittest
import numpy as np
from coastal import Transects


class CoastalTests(unittest.TestCase):
    def test_forced_and_quiet_sections(self):
        m = Transects()
        depth = np.ones((9, 240))
        speed = np.zeros_like(depth)
        speed[4, 80:150] = 1
        for _ in range(40):
            bed = m.step(depth, speed)
        np.testing.assert_allclose(bed.sum(1), 0, atol=1e-9)
        np.testing.assert_allclose(bed[0], bed[-1], atol=1e-6)
        np.testing.assert_allclose(bed[3], bed[5], atol=1e-6)
        self.assertGreater(np.max(abs(bed[4]-bed[3])), 1e-5)
        with self.assertRaises(ValueError):
            m.step(-depth, speed)


if __name__ == '__main__':
    unittest.main()
