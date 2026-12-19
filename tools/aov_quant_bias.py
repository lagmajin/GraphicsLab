"""Estimate the 8-bit sRGB quantization bias of the caustic AOV.

AOV 1 stores log2(1 + e) / 16 through the linear->sRGB 8-bit output. e(y) is
convex, so round-to-nearest in y is biased; the interval midpoint removes it. For every
pixel code we know the y interval it represents, so the mid-point of the
corresponding e interval is an unbiased-ish estimate of the true e. Comparing
the naive decoded mean with the interval-midpoint mean gives the bias.

Run with the bundled venv:
  ...\\python.exe .\\tools\\aov_quant_bias.py scenes\\caustic_patch.json captures\\patch_aov1.png
"""
import json
import sys

import mitsuba as mi
import numpy as np

from caustic_profile import camera_basis

mi.set_variant("scalar_rgb")

EDGES = np.array([0.0, 0.02, 0.05, 0.10])


def e_of_y(y):
    return np.exp2(16.0 * np.maximum(y, 0.0)) - 1.0


def main(scene_path, aov_path):
    scene = json.load(open(scene_path, encoding="utf-8-sig"))
    ball = next(o for o in scene["objects"] if o["type"] == "sphere")
    center = np.array(ball["center"], float)
    cam = scene["camera"]
    pos, fwd, right, up = camera_basis(cam)
    img = np.array(
        mi.Bitmap(aov_path).convert(mi.Bitmap.PixelFormat.RGB, mi.Struct.Type.Float32),
        dtype=np.float64,
    )[..., :3]
    x = np.clip(img, 0, 1)
    y = np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4).mean(axis=2)
    h, w = y.shape
    half_h = 0.5 * cam["sensorHeightMm"]
    half_w = half_h * w / h
    vals = []
    for py in range(h):
        for px in range(w):
            ndc = np.array([(px + 0.5) / w * 2 - 1, -((py + 0.5) / h * 2 - 1)])
            local = np.array([ndc[0] * half_w, ndc[1] * half_h, cam["focalLengthMm"]])
            d = fwd * local[2] + right * local[0] + up * local[1]
            d /= np.linalg.norm(d)
            if d[1] >= -1e-6:
                continue
            tf = -pos[1] / d[1]
            hit = pos + d * tf
            r = np.hypot(hit[0] - center[0], hit[2] - center[2])
            i = np.searchsorted(EDGES, r) - 1
            if 0 <= i < len(EDGES) - 1:
                vals.append((i, y[py, px]))
    vals = np.array(vals)
    print(f"{aov_path}: per-annulus 8-bit bias")
    for i, (lo, hi) in enumerate(zip(EDGES[:-1], EDGES[1:])):
        yy = vals[vals[:, 0] == i][:, 1]
        if len(yy) == 0:
            continue
        naive = e_of_y(yy).mean()
        code = np.round(yy * 255.0)
        lo_y = np.maximum(code - 0.5, 0) / 255.0
        hi_y = np.minimum(code + 0.5, 255) / 255.0
        mid = 0.5 * (e_of_y(lo_y) + e_of_y(hi_y))
        print(
            f"  {lo*100:3.0f}-{hi*100:3.0f} cm: n={len(yy):5d} naive={naive:8.3f} "
            f"midpoint={mid.mean():8.3f} correction={mid.mean()/naive:.3f}"
        )


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
