"""Integer cohort allocation and fixed-weight pilot estimator regression tests."""
from pathlib import Path
import sys
import unittest
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from hdr_sequence import decode_pixel_budget


def allocations(sd, average):
    """NumPy oracle for the integer prefix differences in pixel_budget.hlsli."""
    pilot = min(4, max(2, average//4))
    score = np.rint(64*sd/(sd+.15)).astype(np.int64)
    padded = np.pad(score, 1, mode="edge")
    s = 4*score+padded[1:-1, :-2]+padded[1:-1, 2:]+padded[:-2, 1:-1]+padded[2:, 1:-1]
    weights = 32+np.minimum((s+4)//8, 32 if average > 85 else 64)
    span = (weights.size+15)//16
    matrix = np.pad(weights.ravel(), (0, span*16-weights.size)).reshape(16, span)
    slots = (matrix>0).sum(axis=0)
    total = matrix.sum(axis=0)
    spare = min(average//2, average-pilot-1, 128-average if average > 85 else (128-average)//2)
    h = np.arange(span, dtype=np.uint32)
    h ^= h>>16
    h *= 0x7feb352d
    h ^= h>>15
    h *= 0x846ca68b
    h ^= h>>16
    cumulative = (matrix.cumsum(axis=0)*(slots*spare)+h%total)//total
    return (average-spare+np.diff(cumulative, axis=0, prepend=0)).ravel()[:sd.size].reshape(sd.shape)


class PixelBudgetTests(unittest.TestCase):
    def test_budget_changes(self):
        from tempfile import TemporaryDirectory
        from compare_pixel_budget import budget_changes
        from hdr_sequence import save_exr
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "pixel_budget").mkdir()
            frames = range(37, 40)
            for i, counts in zip(frames, ([8,8,8], [7,8,9], [7,8,9])):
                budget = np.zeros((1,3,3), np.float32)
                budget[..., 0] = counts
                budget[..., 2] = 2
                save_exr(root / "pixel_budget" / f"frame_{i:06d}.exr", budget)
            metrics = budget_changes(root, frames, 8, budget.shape)
            self.assertAlmostEqual(metrics["mean_abs_delta_spp"], 1/3)
            self.assertAlmostEqual(metrics["changed_fraction"], 1/3)
            with self.assertRaises(ValueError):
                budget_changes(root, range(37, 41), 8, budget.shape)

    def test_exact_budget_and_caps(self):
        rng = np.random.default_rng(42)
        for shape in ((2, 2), (3, 7), (12, 11), (23, 32)):
            for n in range(4, 128):
                sd = np.exp(rng.uniform(-12, 10, shape)).astype(np.float32)
                count = allocations(sd, n)
                self.assertEqual(count.sum(), n*sd.size)
                self.assertLessEqual(count.max(), 128)
                self.assertGreater(count.min(), min(4, max(2, n//4)))

    def test_flat_and_contrast(self):
        sd = np.zeros((16, 32), np.float32)
        np.testing.assert_array_equal(allocations(sd, 8), 8)
        sd[8:] = 1
        count = allocations(sd, 8)
        self.assertGreater(count[8:].mean(), count[:8].mean())

    def test_pilot_weight(self):
        # Two equally probable pilot results; additional samples have mean 1.
        # The noisy pilot earns more work. A count-weighted merge is biased.
        pilot = np.array([0., 2.])
        budget = np.array([5, 11])
        self.assertNotAlmostEqual((1+2*(pilot-1)/budget).mean(), 1.)
        self.assertAlmostEqual((1+2*(pilot-1)/8).mean(), 1.)

    def test_indirect_history_has_no_current_pilot(self):
        plane = np.array([[[1,.04,0,-1], [3,.7,0,-1]]],np.float32)
        np.testing.assert_array_equal(decode_pixel_budget(plane,2,indirect=True), plane[..., :3])
        with self.assertRaises(ValueError):
            decode_pixel_budget(plane,2)
        for channel, value in ((0,2), (1,-1), (2,1), (3,0)):
            invalid = plane.copy()
            invalid[0,0,channel] = value
            with self.assertRaises(ValueError):
                decode_pixel_budget(invalid,2,indirect=True)
        plane[0,:,0] = [1,7]
        with self.assertRaises(ValueError):
            decode_pixel_budget(plane,4,indirect=True)

    def test_reject_corrupt_readback(self):
        a = np.array([[[7,.1,2,-1], [9,.2,2,-1]]],np.float32)
        np.testing.assert_array_equal(decode_pixel_budget(a,8), a[..., :3])
        for channel, value in ((0,6), (0,7.5), (1,-1), (1,np.nan), (2,3), (3,0)):
            bad = a.copy()
            bad[0,0,channel] = value
            with self.assertRaises(ValueError):
                decode_pixel_budget(bad, 8)


if __name__ == "__main__":
    unittest.main()
