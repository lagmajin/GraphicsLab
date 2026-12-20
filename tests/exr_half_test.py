"""Check planar HALF framing, range errors and lossless codecs."""
import io
from pathlib import Path
import struct
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from exr_stream import FrameStream
from hdr_sequence import cv, half_encoder, save_exr


class HalfTests(unittest.TestCase):
    def test_odd_pitch_and_variance(self):
        job = dict(half=True, frames=1, start=8, command=[])
        reader = FrameStream(job, (2, 1, 3, 4), True)
        color = np.array([[0, 1, 2, 99], [3, 4, 5, 99], [6, 7, 8, 99]], "<f2")
        variance = np.array([-1.25, -1.000001, -1.5], "<f4")
        guide = np.arange(12, dtype="<f4").reshape(1, 3, 4)
        data = bytearray(color.tobytes() + variance.tobytes() + guide.tobytes())
        self.assertEqual(reader.size, len(data))
        reader.shared = data
        reader.child = SimpleNamespace(stdout=io.BytesIO(struct.pack("<4I", 0, 8, len(data), 1)))
        rgb, marker, planes = reader.read()
        data[:] = bytes(len(data))
        np.testing.assert_array_equal(rgb[:, 0], color[:, :3])
        np.testing.assert_array_equal(marker[0], variance)
        np.testing.assert_array_equal(planes[1], guide)

    def test_lossless_channels(self):
        color = np.array([0, 1, -0.25, 65504, 2**-24, 2**-14], np.float16).reshape(3, 1, 2)
        bgr = color[::-1].transpose(1, 2, 0)
        with tempfile.TemporaryDirectory() as work:
            for codec in ("none", "piz", "zip", "zips", "rle"):
                path = Path(work) / (codec + ".exr")
                write, _ = half_encoder(codec, 2)
                write(path, color)
                np.testing.assert_array_equal(cv.imread(str(path), -1), bgr)
                save_exr(path, color.transpose(1, 2, 0).astype(np.float32), codec)
                np.testing.assert_array_equal(cv.imread(str(path), -1), bgr)

    def test_fallback_and_invalid_values(self):
        with patch.dict(sys.modules, {"OpenEXR": None}):
            write, backend = half_encoder("piz", 1)
        self.assertEqual(backend, "OpenCV")
        color = np.ones((3, 2, 3), np.float16)
        with tempfile.TemporaryDirectory() as work:
            path = Path(work) / "fallback.exr"
            write(path, color)
            np.testing.assert_array_equal(cv.imread(str(path), -1), color.transpose(1, 2, 0))
            for value in (np.inf, -np.inf, np.nan):
                color[1, 0, 1] = value
                with self.assertRaisesRegex(ValueError, "overflow"):
                    write(path, color)
