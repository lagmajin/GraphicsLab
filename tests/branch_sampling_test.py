"""Check finite-grid selection, adaptive payoff, and branch AOV validation."""
from pathlib import Path
import sys
import unittest
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from hdr_sequence import decode_branch_prior, decode_branch_stats


class BranchSamplingTests(unittest.TestCase):
    def test_prior_tags_and_reset(self):
        cold = np.array([[[0., 0., 1., -1.]]], np.float32)
        warm = np.array([[[1., 35., .25, -1.]]], np.float32)
        np.testing.assert_array_equal(decode_branch_prior(cold, 4, True), cold[..., :3])
        np.testing.assert_array_equal(decode_branch_prior(warm, 4, False), warm[..., :3])
        with self.assertRaises(ValueError):
            decode_branch_prior(warm, 4, True)
        for index, bad in ((0, 2), (1, -1), (1, .5), (2, np.nan), (2, 4.1), (3, 0)):
            plane = warm.copy()
            plane[..., index] = bad
            with self.assertRaises(ValueError):
                decode_branch_prior(plane, 4, False)

    def test_merge_includes_between_pixel_variance(self):
        # Different constant neighborhoods have zero individual variance.
        # Their merged variance must still include the mean difference.
        groups = ([1., 1., 1.], [4., 4.], [6.])
        n = mu = m2 = 0.
        for group in groups:
            k = len(group)
            delta = np.mean(group)-mu
            m2 += np.var(group)*k + delta**2*n*k/(n+k)
            mu += delta*k/(n+k)
            n += k
        samples = np.concatenate(groups)
        self.assertAlmostEqual(mu, samples.mean())
        self.assertAlmostEqual(m2/(n-1), samples.var(ddof=1))

    def test_log_packet_precision(self):
        # 12-bit mean/stddev, 8-bit count. Values are clamped only in the prior.
        v = np.array([0., .05, 1., 1e2, 1e5, 1e9])
        code = np.minimum(4095, np.rint(128*np.log2(1+v))).astype(np.uint32)
        for count in (0, 1, 2, 128):
            word = count | (code << 8) | (code[::-1] << 20)
            np.testing.assert_array_equal(word & 255, count)
            np.testing.assert_array_equal((word >> 8) & 4095, code)
            np.testing.assert_array_equal(word >> 20, code[::-1])
        decoded = np.exp2(code.astype(float)/128)-1
        self.assertTrue(np.all(abs(decoded-v)/(1+v) < .00272))

    def test_rotations_and_weighted_mean(self):
        # Enumerate every phase on a small grid, including fractional quotas.
        grid = 256
        for size in (1, 3, 4, 7, 8, 16, 63, 64):
            offsets = np.arange(size) * grid // size
            phases = (np.arange(grid)[:, None] + offsets) % grid
            f = np.linspace(.02, .96, size)
            r = 3 + np.arange(size)
            t = 1 / r
            for odds in (.25, 1., 4.):
                q = f*odds / (f*odds+1-f)
                slots = np.rint(q*grid).clip(1, grid-1)
                q = slots/grid
                value = np.where(phases < slots, f*r/q, (1-f)*t/(1-q))
                np.testing.assert_allclose(value.mean(axis=0), f*r+(1-f)*t, rtol=1e-12)

    def test_welford_and_shrinkage(self):
        def sigma(values):
            mean = m2 = 0.
            for i, x in enumerate(values, 1):
                delta = x-mean
                mean += delta/i
                m2 += delta*(x-mean)
            n = len(values)
            if n >= 2:
                self.assertAlmostEqual(m2/(n-1), np.var(values, ddof=1))
            return ((m2 + 2*.4**2 + .04*n*mean**2)/(max(n-1, 0)+2))**.5
        stable = sigma([1]*4)
        noisy = sigma([0, 0, 0, 4])
        self.assertGreater(noisy, stable)
        self.assertGreater(sigma([]), 0)
        for f in (.001, .04, .50, .995):
            for odds in (noisy/stable, stable/noisy):
                k = np.clip(odds, .25, 4.)
                q = f*k/(f*k + 1-f)
                self.assertLessEqual(max(f/q, (1-f)/(1-q)), 4.000001)
                self.assertEqual(q > f, odds > 1)

    def test_decode_counts(self):
        a = np.array([[[0, 4, -2, -8], [0, 0, -1, -1]]], np.float32)
        v, n = decode_branch_stats(a, 8)
        np.testing.assert_array_equal(n, [[[1, 7], [0, 0]]])
        np.testing.assert_array_equal(v, [[[0, 4], [0, 0]]])
        for index, invalid in [(0, -1), (1, np.nan), (2, 0), (2, -1.5), (3, -9)]:
            bad = a.copy()
            bad[0, 0, index] = invalid
            with self.assertRaises(ValueError):
                decode_branch_stats(bad, 8)


if __name__ == "__main__":
    unittest.main()
