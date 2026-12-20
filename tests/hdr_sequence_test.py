"""Run with python tests/hdr_sequence_test.py from the repository root."""
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from hdr_sequence import suppress_fireflies, cv, decode_variance, np, save_exr, temporal
from unittest.mock import patch


class HDRTests(unittest.TestCase):
    def test_sync_float_rgb_round_trip(self):
        from hdr_sequence import sync_float_encoder
        pixels = np.array([[[1.25, -0.25, 70000.], [2., 4., 8.]]], dtype=np.float32)
        with tempfile.TemporaryDirectory() as d:
            path = Path(d)/"hdr.exr"
            for codec in ("zip", "none", "piz"):
                encode, _ = sync_float_encoder(codec, 2)
                encode(path, pixels)
                np.testing.assert_array_equal(cv.imread(str(path), -1)[:,:,::-1], pixels)
            with self.assertRaises(ValueError):
                encode(path, pixels*np.nan)

    def test_fireflies(self):
        rgb = np.full((9, 9, 3), .1, np.float32)
        rgb[4, 4] = [10, 2, 1]
        albedo = np.full_like(rgb, .6)
        normal = np.zeros_like(rgb)
        normal[..., 2] = 1
        surface = albedo, normal
        original = rgb.copy()
        filtered = suppress_fireflies(rgb, surface, 8)
        np.testing.assert_array_equal(rgb, original)
        self.assertEqual(filtered.dtype, rgb.dtype)
        self.assertLess(filtered[4, 4, 0], 1)
        np.testing.assert_allclose(filtered[4, 4] / filtered[4, 4, 0], [1, .2, .1])
        self.assertEqual(np.count_nonzero(filtered != rgb), 3)
        self.assertIs(suppress_fireflies(rgb, None, 0), rgb)
        rgb[4, 5] = rgb[4, 4]
        np.testing.assert_array_equal(suppress_fireflies(rgb, surface, 8), rgb)
        albedo[:, 5:] = 0
        np.testing.assert_array_equal(suppress_fireflies(original, surface, 8), original)
        with self.assertRaises(ValueError):
            suppress_fireflies(original, None, 8)

    def test_variance_marker(self):
        tag = np.array([-1, -1.125, -1.5], np.float32)
        np.testing.assert_array_equal(decode_variance(tag), [0, 1/64, .25])
        for value in (0, 1, -1.51, np.nan, np.inf):
            with self.assertRaises(ValueError):
                decode_variance(np.array([value], np.float32))

    def test_legacy_and_invalid_guides(self):
        rng = np.random.default_rng(15)
        a, b = rng.random((2, 32, 48, 3), dtype=np.float32)
        v = np.zeros(a.shape[:2], np.float32)
        np.testing.assert_array_equal(temporal(a, b, b), temporal(a, b, b, v, v))
        for invalid in (None, v[:-1], v + .3, v + np.nan, v.astype(np.float64)):
            with self.assertRaises(ValueError):
                temporal(a, b, b, v, invalid)

    def test_variance_reprojects_with_color(self):
        a = np.ones((32, 48, 3), np.float32)
        b = a + .02
        v = np.zeros(a.shape[:2], np.float32)
        v[:, 12] = .04
        back = np.zeros((*v.shape, 2), np.float32)
        back[..., 0] = 2
        with patch("hdr_sequence.flow", side_effect=[back, -back, back, -back]):
            follow = temporal(a, b, b, v, np.roll(v, 2, axis=1))
            reject = temporal(a, b, b, v, v)
        self.assertGreater(follow[16, 12, 0], 1.001)
        self.assertAlmostEqual(reject[16, 12, 0], 1., places=6)
        np.testing.assert_array_equal(follow[:, -2:], a[:, -2:])

    def test_stable_glints_and_departing_surface(self):
        frames = np.random.default_rng(4).normal(1, .04, (16, 48, 64, 3)).astype(np.float32)
        v = np.full(frames.shape[1:3], .01, np.float32)
        old, new = [frames[0]], [frames[0]]
        for a, b in zip(frames, frames[1:]):
            old.append(temporal(b, a, old[-1]))
            new.append(temporal(b, a, new[-1], v, v))
        self.assertLess(np.std(new[4:]), np.std(old[4:]))
        a = np.ones_like(frames[0])
        b = a + .04
        legacy = temporal(a, b, b)
        guided = temporal(a, b, b, v*0, v)
        self.assertLess(np.mean(guided-a), .01*np.mean(legacy-a))

    def test_float_roundtrip(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "rgb.exr"
            image = np.array([[[0.0001, 1.25, 33000.125], [7.1, 0, 2]]], np.float32)
            save_exr(path, image)
            result = cv.imread(str(path), cv.IMREAD_UNCHANGED)
            self.assertEqual(result.dtype, np.float32)
            np.testing.assert_array_equal(result[:, :, ::-1], image)

    def test_static_noise(self):
        rng = np.random.default_rng(21)
        frames = rng.normal(1, 0.04, (16, 64, 96, 3)).astype(np.float32)
        output = [frames[0]]
        for a, b in zip(frames, frames[1:]):
            output.append(temporal(b, a, output[-1]))
        self.assertLess(np.std(output[4:]), 0.8 * np.std(frames[4:]))

    def test_departing_highlight(self):
        old = np.ones((64, 96, 3), np.float32)
        new = old.copy()
        old[20:40, 10:30] = 100
        new[20:40, 50:70] = 100
        out = temporal(new, old, old)
        np.testing.assert_allclose(out, new, atol=1e-4)


if __name__ == "__main__":
    unittest.main()
