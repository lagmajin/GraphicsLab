"""Regression tests for paired surface denoising and independent reference metrics."""
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from compare_surface_guides import check_runs, measure, np
from hdr_sequence import SpatialFilter, decode_surface_guides


class SurfaceTests(unittest.TestCase):
    def test_foliage_history(self):
        from primary_motion import primary_motion, decode_foliage
        record = np.zeros((3,5,4),np.float32)
        record[...,2:] = 2
        record[:,1:3,3] = -2
        record[0,0,2:] = -1
        clean, mask = decode_foliage(record)
        self.assertEqual(clean[0,0,3], -1)
        self.assertEqual(mask.sum(), 6)
        self.assertEqual(record[1,1,3], -2)
        depth = clean[...,2]
        field = primary_motion(clean, depth, mask, mask)
        np.testing.assert_array_equal(field[...,2], 1)
        # Moving from a leaf to same-depth ground must invalidate history.
        moved = primary_motion(clean, depth, mask, np.zeros_like(mask))
        self.assertFalse(moved[...,2][mask].any())
        clean[1,2,0] = .5
        self.assertEqual(primary_motion(clean, depth, mask, mask)[1,2,2], 0)
        with self.assertRaises(ValueError):
            primary_motion(clean, depth, mask, None)

    def test_primary_depth(self):
        from primary_motion import primary_motion
        plane = np.zeros((4, 6, 4), np.float32)
        plane[..., 2:] = 2
        self.assertFalse(primary_motion(plane, None).any())
        depth = plane[..., 2].copy()
        plane[..., 0] = .5
        depth[:, 2] = 1
        field = primary_motion(plane, depth)
        np.testing.assert_array_equal(field[0, :, 2], [1, 0, 0, 1, 1, 0])
        plane[..., 2:] = -1
        self.assertFalse(primary_motion(plane, depth)[..., 2].any())
        plane[..., 2] = 0
        with self.assertRaises(ValueError):
            primary_motion(plane, depth)

    def test_geometric_motion_skips_flow(self):
        from hdr_sequence import temporal
        x = np.ones((3, 5, 3), np.float32)
        p = np.zeros_like(x)
        with patch("hdr_sequence.flow", side_effect=AssertionError):
            np.testing.assert_array_equal(temporal(x, x, x*0, path=p, previous_path=p), x)

    def test_auto_retry(self):
        x = np.ones((3, 5, 3), np.float32)
        with SpatialFilter("auto") as engine:
            engine.active = "cuda"
            with patch.object(engine, "apply", side_effect=[RuntimeError("allocation"), x]):
                with self.assertWarns(RuntimeWarning):
                    np.testing.assert_array_equal(engine.filter_frame(x), x)
            self.assertEqual(engine.backend, "cpu")
        with SpatialFilter("cuda") as engine:
            with patch.object(engine, "apply", side_effect=RuntimeError("allocation")):
                with self.assertRaises(RuntimeError):
                    engine.filter_frame(x)

    @unittest.skipUnless((Path(__file__).resolve().parents[1]/"tools/oidn/bin/OpenImageDenoise.dll").exists(),
                         "local OIDN not installed")
    def test_shared_cuda_color(self):
        x = np.random.default_rng(11).random((64, 96, 3), dtype=np.float32)
        with SpatialFilter("auto") as engine:
            color = engine.apply(x)
            if engine.active != "cuda":
                self.skipTest("CUDA unavailable")
            guides = (x, np.zeros_like(x))
            expected = .5 * color + .5 * engine.apply(x, guides)
            engine.apply(2*x)
            np.testing.assert_allclose(engine.filter_frame(x, guides), expected, atol=1e-5)
            self.assertEqual(len(engine.gpu), 4)

    @unittest.skipUnless((Path(__file__).resolve().parents[1]/"build/temporal/temporal_cuda.dll").exists(),
                         "CUDA temporal extension not built")
    def test_cuda_history(self):
        from hdr_sequence import temporal
        rng = np.random.default_rng(52)
        shape = (65, 97, 3)
        prev = last = None
        with SpatialFilter("auto") as engine:
            engine.start_primary(False)
            for i in range(4):
                rgb = rng.random(shape, dtype=np.float32)*2
                m = rng.random(shape, dtype=np.float32)
                m[..., :2] -= .5
                m[:3, :, 2] = 0
                current = engine.apply(rgb)
                if engine.active != "cuda":
                    self.skipTest("CUDA unavailable")
                expected = current if not i else temporal(current, prev, expected, path=m,
                                                          previous_path=last, primary=True)
                actual = engine.finish_primary(m, False)
                np.testing.assert_allclose(actual, expected, atol=2e-5, rtol=2e-5)
                np.testing.assert_array_equal(actual[:3], current[:3])
                prev, last = current, m
            self.assertEqual(engine.downloaded, 8*rgb.nbytes)
            self.assertEqual(engine.uploaded, 7*rgb.nbytes)

    def test_decode(self):
        planes = np.zeros((2, 3, 5, 4), np.float32)
        planes[0, ..., 3] = -2
        planes[1, ..., 3] = -3
        planes[1, ..., 2] = -1
        a, n = decode_surface_guides(planes)
        self.assertTrue(a.flags.c_contiguous and n.flags.c_contiguous)
        self.assertEqual(n[1, 1, 2], -1)
        for k, channel, bad in [(0, 0, -.1), (1, 2, np.nan), (0, 3, 0), (1, 3, -2), (1, 1, 1.1)]:
            corrupt = planes.copy()
            corrupt[k, 2, 3, channel] = bad
            with self.assertRaises(ValueError):
                decode_surface_guides(corrupt)

    def test_blend_linear_hdr(self):
        x = np.full((3, 5, 3), 7, np.float32)
        with SpatialFilter() as engine, patch.object(engine, "apply", side_effect=[x, 3*x]):
            np.testing.assert_array_equal(engine.filter_frame(x, (x, x)), 2*x)

    def test_reject_bad_dimensions(self):
        x = np.zeros((3, 5, 3), np.float32)
        with SpatialFilter() as engine, self.assertRaises(ValueError):
            engine.apply(x, (x, x[:, :4]))

    def test_signed_cross_product(self):
        x = np.full((2, 3, 3), 4, np.float32)
        result, state = measure(x, x-1, x+1)
        self.assertEqual(result["cross_mse"], -1)
        self.assertEqual(result["mae"], 0)
        self.assertNotIn("delta_mae", result)
        row, _ = measure(x+3, x, x+2, state)
        self.assertEqual(row["delta_mae"], 2)
        self.assertEqual(row["delta_cross_mse"], 4)
        estimates = [measure(x+2, x+i, x+j)[0]["cross_mse"] for i in (-1,1) for j in (-1,1)]
        self.assertEqual(np.mean(estimates), 4)

    def test_mismatches(self):
        common = dict(width=3, height=2, start=1, frames=2, fps=24, backend="DX12",
                      integrator="mis", linear=True, inputs=[dict(file="scene_generated.bin", sha256="A")])
        runs = [dict(common, seed=i, samples=32 if i else 8, oidnGuides=i==0) for i in range(3)]
        check_runs(runs)
        for bad in [dict(seed=0), dict(seed=1), dict(frames=3), dict(samples=8),
                    dict(inputs=[dict(file="scene_generated.bin", sha256="B")])]:
            with self.assertRaises(ValueError):
                check_runs(runs[:2]+[dict(runs[2], **bad)])

    @unittest.skipUnless((Path(__file__).resolve().parents[1]/"tools/oidn/bin/OpenImageDenoise.dll").exists(),
                         "local OIDN not installed")
    def test_filter_reuse(self):
        x = np.random.default_rng(7).random((48, 64, 3), dtype=np.float32)
        with SpatialFilter() as engine:
            a = engine.apply(x)
            copy = a.copy()
            engine.filter_frame(x*.3, (x, x*0))
            np.testing.assert_array_equal(a, copy)
            np.testing.assert_allclose(engine.apply(x), copy, atol=1e-6)
            with self.assertRaises(ValueError):
                engine.apply(x[:16])
