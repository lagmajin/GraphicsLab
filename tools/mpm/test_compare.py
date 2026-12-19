from scenes import defaults
import unittest
from unittest.mock import patch

import numpy as np
import compare


class ComparisonTests(unittest.TestCase):
    def test_outlier(self):
        state = np.zeros((101, 4), np.float32)
        state[:, 0] = np.arange(101)+20
        state[:, 1] = 7
        state[-1, :2] = [237, 100]
        row = compare.measure(state, 60)
        self.assertEqual(row, [60, 1, 101, 98, 4, 0, 1])

    def test_occupancy(self):
        state = np.zeros((7, 4), np.float32)
        state[:, 0] = [1, 2, 2, 3, 3, 3, 3]
        image = compare.base64.b64decode(compare.snapshot(state))
        self.assertEqual(len(image), 240*112//4)
        self.assertEqual(image[0], 0b11100100)

    def test_conditions(self):
        a = dict(scene='pour', model='sand', settings=defaults('dry'))
        b = dict(scene='pour', model='sand', settings=defaults('loose'))
        self.assertEqual(compare.difference([a, b]), ['friction', 'floor'])
        b['scene'] = 'column'
        with self.assertRaises(ValueError):
            compare.difference([a, b])
        b['scene'] = 'pour'
        b['model'] = 'snow'
        with self.assertRaises(ValueError):
            compare.difference([a, b])

    @patch('compare.subprocess.run')
    def test_duplicate_sweep_does_not_bake(self, run):
        with self.assertRaises(ValueError):
            compare.sweep('column', 'friction', ['0.6', '0.60'], 'duplicate-test')
        run.assert_not_called()


if __name__ == '__main__':
    unittest.main()
