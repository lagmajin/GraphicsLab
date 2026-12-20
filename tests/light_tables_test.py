"""Numerical invariants for the data uploaded by the SLM1 generator."""
import sys
from pathlib import Path
import unittest
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from light_tables import environment_spread, mip_levels, probe_luma, textured_weights, LUMA, distribution, environment_table, mesh_table


class LightTables(unittest.TestCase):
    def test_effective_sky_coverage(self):
        rgb = np.ones((8,16,3))
        def coverage():
            return environment_spread(environment_table(rgb)[0][...,3])
        self.assertAlmostEqual(coverage(),1.,places=5)
        rgb[:,:12] = 0
        self.assertAlmostEqual(coverage(),.25,places=5)
        rgb[:4] = 0
        self.assertAlmostEqual(coverage(),.125,places=5)

    def test_constant_sky(self):
        sky, _, rows = environment_table(np.ones((32, 64, 3)))
        np.testing.assert_allclose(sky[..., 3], 1/(4*np.pi), rtol=3e-5)
        self.assertEqual(rows[-1], 1)
        self.assertGreater(rows[16]-rows[15], rows[0])

    def test_dark_and_sparse_sky(self):
        image = np.zeros((8, 16, 3))
        np.testing.assert_allclose(environment_table(image)[0][..., 3], 1/(4*np.pi), rtol=1e-5)
        image[3, 1] = 2
        image[3, 4] = 6
        sky, cols, _ = environment_table(image)
        self.assertEqual(cols[3, 1], .25)
        self.assertEqual(np.count_nonzero(sky[..., 3]), 2)
        omega = -np.diff(np.cos(np.linspace(0,np.pi,9))) * 2*np.pi/16
        self.assertAlmostEqual((sky[..., 3]*omega[:, None]).sum(), 1, places=6)

    def test_packed_rows_match_full_precision_build(self):
        h, w = 513, 515
        rgb = np.random.default_rng(17).random((h, w, 3), dtype=np.float32)
        cells, cols, rows = environment_table(rgb)
        omega = -np.diff(np.cos(np.linspace(0, np.pi, h+1))) * (2*np.pi/w)
        mass = (rgb @ LUMA) * omega[:, None]
        expected, py = distribution(mass.sum(axis=1))
        conditional, px = distribution(mass)
        np.testing.assert_array_equal(rows, expected)
        np.testing.assert_array_equal(cols, conditional)
        np.testing.assert_array_equal(cells[..., :3], rgb)
        np.testing.assert_array_equal(cells[..., 3], (px*(py/omega)[:, None]).astype("f4"))
        self.assertEqual(sum(a.nbytes for a in (cells, cols, rows)), 20*w*h+4*h)

    def test_linear_filter_wraps_at_texel_centers(self):
        uv = np.array([[[.25,0],[.75,1],[0,0],[-.25,0],[1.0,.5]]])
        light = np.array([[1., 3.]])
        np.testing.assert_allclose(probe_luma(light, uv, True), [[1,3,2,3,2]])
        np.testing.assert_allclose(probe_luma(light, uv, False), [[1,3,1,3,1]])

    def test_odd_mip_energy(self):
        for h,w in [(7,13),(1,9),(11,1),(4,4)]:
            image = np.zeros((h,w,3), np.float32)
            image[-1,-1] = [25,1,.3]
            levels = list(mip_levels(image))
            self.assertEqual(levels[-1].shape, (1,1,3))
            for level in levels:
                np.testing.assert_allclose(level.mean((0,1)), image.mean((0,1)), rtol=1e-5)

    def test_textured_triangle(self):
        uv = np.array([[[0.,0.],[1.,0.],[0.,1.]]])
        rgb = np.ones((64,64,3))
        _, cdf = textured_weights(uv, rgb, np.ones(3))
        np.testing.assert_array_equal(cdf[0], np.arange(1,17)/16)
        rgb[:, :32] = 0
        _, cdf = textured_weights(uv, rgb, np.ones(3))
        self.assertGreater(np.ptp(np.diff(cdf[0])), .05)
        rgb[:] = 0
        rgb[0,0] = 1
        avg, cdf = textured_weights(uv, rgb, np.ones(3))
        self.assertGreater(avg[0], 0)
        self.assertTrue(np.all(np.diff(cdf[0], prepend=0) > 0))

    def test_shared_srgb_texture_after_odd_environment(self):
        import cv2
        import struct
        import subprocess
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            binary = base / "scene.bin"
            sky = base / "sky.hdr"
            tex = base / "lamp.png"
            self.assertTrue(cv2.imwrite(str(sky), np.ones((3, 5, 3), np.float32)))
            self.assertTrue(cv2.imwrite(str(tex), np.array([[[0,128,255,0]]], np.uint8)))
            binary.write_bytes(struct.pack("<4sIII", b"SLM1", 1, 0, 1) + bytes(48))
            args = [sys.executable, str(Path(__file__).resolve().parents[1]/"tools/light_tables.py"),
                    str(binary), "--luma", "1,1", "--map", str(sky)]
            for i in range(2):
                args.extend(["--emission", str(i), str(tex), "1", "1", "1"])
            macros = subprocess.check_output(args, text=True)
            data = binary.read_bytes()
            self.assertEqual(macros.count("int3(78,1,1)"), 2)
            self.assertEqual(len(data), 16 + 48 * struct.unpack_from("<I", data, 12)[0])
            self.assertEqual(len(data), 64 + 7*48)
            np.testing.assert_allclose(np.frombuffer(data, "<f4", 3, 64 + 78*4),
                                       [1, .21586, 0], atol=1e-5)

    def test_invalid_sky(self):
        for value in (np.nan, -1, np.inf):
            with self.assertRaises(ValueError):
                environment_table(np.full((1, 2, 3), value))

    def test_mesh_area_and_emission(self):
        tris = np.zeros((4, 40), np.float32)
        tris[:, 4] = [2, 2, 4, 0]
        tris[:, 9] = 1
        tris[:, 36].view(np.int32)[:] = [0, 1, 2, 2]
        self.assertTrue(mesh_table(tris, np.array([0, 1, 2])))
        np.testing.assert_allclose(tris[:, 37], [0, .2, 1, 1])
        np.testing.assert_allclose(tris[:, 38], [0, .2, .4, 0])

    def test_rounded_probabilities(self):
        cdf, widths = distribution(np.array([1., 1e-14, 1.]))
        self.assertEqual(cdf[0], cdf[1])
        self.assertEqual(widths[1], 0)
        self.assertEqual(widths.sum(), 1)


if __name__ == "__main__":
    unittest.main()
