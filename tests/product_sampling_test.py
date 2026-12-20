"""Enumerate candidate sets and all reservoir outcomes, including duplicates."""
from itertools import product
import unittest
import numpy as np


class ProductSamplingTest(unittest.TestCase):
    def test_light_and_bsdf_mis(self):
        # Discrete angular cells of unit measure, one dark and one occluded.
        p = np.array([.51,.1,.27,.12])
        b = np.array([.1,.2,.35,.35])
        rgb = np.array([[0,0,0],[1,2,12],[9,8,7],[4,1,.02]])
        visibility = np.array([1,1,0,1])
        mis = p*p/(p*p+b*b)
        values = rgb*(mis/p)[:,None]
        weights = np.abs(values).max(axis=1)
        for count in [1,2,4]:
            result = np.zeros(3)
            for indices in product(range(4),repeat=count):
                ids = np.array(indices)
                total = 0
                survival = np.zeros(count)
                for j,w in enumerate(weights[ids]):
                    if not w:
                        continue
                    total += w
                    survival *= 1-w/total
                    survival[j] = w/total
                for j,i in enumerate(ids):
                    if survival[j]:
                        result += (np.prod(p[ids])*survival[j]*visibility[i]*
                                   values[i]/weights[i]*(total/count))
            continuation = (rgb*((1-mis)*visibility)[:,None]).sum(0)
            np.testing.assert_allclose(result+continuation,visibility@rgb)
