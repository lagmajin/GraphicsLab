import unittest
import numpy as np
from littoral import Littoral


class SurfaceTest(unittest.TestCase):
    def setUp(self):
        self.shape = (96, 256)
        self.water = np.zeros((*self.shape, 5))
        self.depth = np.full(self.shape, .15)
        self.film = np.zeros(self.shape)

    def advance(self, model):
        model.step(self.water, self.depth, model.change, 1/60, self.film)

    def test_rest_and_reversal(self):
        model = Littoral(self.shape, .18)
        self.advance(model)
        self.assertFalse(model.change.any())
        self.water[40:55, 105:140, 3] = .83
        self.advance(model)
        self.assertLess(model.change[48, 105], 0)
        self.assertGreater(model.change[48, 140], 0)
        self.assertAlmostEqual(model.change.sum(), 0)
        self.assertGreater(model.crossings, 0)
        reverse = Littoral(self.shape, .18)
        self.water *= -1
        self.advance(reverse)
        np.testing.assert_allclose(reverse.change, -model.change)
        control = Littoral(self.shape, .18, alongshore=False)
        self.advance(control)
        self.assertFalse(control.change.any())

    def test_film_recession(self):
        model = Littoral(self.shape, .18)
        self.film[62:66,120:135] = 1.5
        self.advance(model)
        self.film.fill(0)
        for _ in range(60):
            self.advance(model)
        self.assertGreater(model.runoff[59, 126], 0)
        self.assertGreaterEqual(model.runoff.min(), 0)
        self.assertGreater(model.change.max(), 0)
        self.assertLess(model.change.min(), 0)
        self.assertAlmostEqual(model.change.sum(), 0)


if __name__ == '__main__':
    unittest.main()
