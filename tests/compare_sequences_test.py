"""Regression tests for matched frame comparisons."""
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from compare_sequences import errors, np, sequence


class SequenceTests(unittest.TestCase):
    def test_temporal_error_uses_reference_motion(self):
        a = np.full((4, 5, 3), 3, dtype=np.float32)
        first, residual = errors(a, a, None)
        self.assertIsNone(first["delta_log_mae"])
        second, _ = errors(2*a, 2*a, residual)
        self.assertEqual(second["delta_log_mae"], 0)
        frozen, _ = errors(a, 2*a, residual)
        self.assertGreater(frozen["delta_log_mae"], 0)

    def test_missing_frame(self):
        with tempfile.TemporaryDirectory() as d:
            for i in (17, 19):
                (Path(d) / f"frame_{i:06d}.exr").touch()
            with self.assertRaises(ValueError):
                sequence(Path(d))

    def test_no_implicit_resize(self):
        a = np.ones((4, 5, 3), dtype=np.float32)
        with self.assertRaises(ValueError):
            errors(a, a[:1], None)


if __name__ == "__main__":
    unittest.main()
