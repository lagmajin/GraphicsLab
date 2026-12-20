"""Independent branch motion, energy partition and disocclusion regressions."""
import unittest
from pathlib import Path
import sys
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from hdr_sequence import DielectricHistory, np, split_spatial, temporal


class DielectricTests(unittest.TestCase):
    def setUp(self):
        self.rgb = np.ones((32, 48, 3), np.float32)
        self.glass = self.rgb[..., 0].copy()
        self.path = np.zeros_like(self.rgb)
        self.path[..., 2] = 1

    def test_conservation_and_background(self):
        rng = np.random.default_rng(1)
        rgb = rng.random(self.rgb.shape, dtype=np.float32) * 100
        current = rgb * .9
        refl = rgb * rng.random(self.rgb.shape, dtype=np.float32)
        self.path[:, :12, 2] = -1
        t, r = split_spatial(rgb, refl, current, self.path)
        np.testing.assert_allclose(t+r, current, rtol=1e-6)
        np.testing.assert_array_equal(r[:, :12], 0)
        t, r = split_spatial(rgb*0, refl*0, current*0, self.path)
        np.testing.assert_array_equal(t+r, 0)

    def test_opposite_shifts_and_independent_rejection(self):
        # Keep both histories within the flat-region clip limit.
        state = DielectricHistory()
        t, r = self.path.copy(), self.path.copy()
        t[..., 0] = 2
        r[..., 0] = -2
        def step():
            return state.update(self.rgb, self.rgb*.25, self.rgb, None, t, r, self.glass)
        step()
        state.filtered[0][16, 26] += .009
        state.filtered[1][16, 22] -= .009
        step()
        self.assertGreater(state.filtered[0][16, 24, 0], .757)
        self.assertLess(state.filtered[1][16, 24, 0], .243)
        r = r.copy()
        r[..., 2] = 0
        step()
        self.assertGreater(state.filtered[0][16, 22, 0], .755)
        self.assertAlmostEqual(state.filtered[1][16, 26, 0], .25, places=6)

    def test_unresolved_transmission_requires_same_glass_and_round_trip(self):
        invalid = self.path * 0
        old = self.rgb + .01
        def apply(previous, error):
            with patch("hdr_sequence.flow", side_effect=[invalid[..., :2], invalid[..., :2]+error]):
                return temporal(self.rgb, old, old, path=invalid, previous_path=self.path,
                                glass=self.glass, previous_glass=previous)
        self.assertGreater(apply(self.glass, 0)[16, 24, 0], 1.005)
        np.testing.assert_array_equal(apply(self.glass + 1, 0), self.rgb)
        np.testing.assert_array_equal(apply(self.glass, 1), self.rgb)
        np.testing.assert_array_equal(apply(self.glass*0, 0), self.rgb)

    def test_no_glass_matches_single_path(self):
        state = DielectricHistory()
        fields = self.path.copy()
        fields[..., 2] = -1
        def step(rgb):
            return state.update(rgb, rgb*0, rgb, None, fields, fields, self.glass*0)
        step(self.rgb)
        other = self.rgb * .99
        np.testing.assert_array_equal(step(other), temporal(other, self.rgb, self.rgb,
                                                          path=fields, previous_path=fields))


if __name__ == "__main__":
    unittest.main()
