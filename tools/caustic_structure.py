"""Measure the spatial structure of the caustic AOV (1).

A smooth blob and a fine caustic web can have the same mean, so this reports
high-frequency content inside the bright caustic mask: the standard deviation
of the image minus a 3x3 box blur, normalized by the mean.

Run with the bundled venv:
  .\\tools\\mitsuba-venv\\Scripts\\python.exe .\\tools\\caustic_structure.py captures\\pool_aov1.png
"""
import sys

import mitsuba as mi
import numpy as np

mi.set_variant("scalar_rgb")


def load_linear(path):
    a = np.array(
        mi.Bitmap(path).convert(mi.Bitmap.PixelFormat.RGB, mi.Struct.Type.Float32),
        dtype=np.float64,
    )[..., :3]
    x = np.clip(a, 0.0, 1.0)
    lin = np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)
    # AOV 1 stores Reinhard(e): invert back to e = y / (1 - y) so the metric is
    # independent of the display encoding.
    y = lin.mean(axis=2)
    return y / np.maximum(1.0 - y, 1e-4)


def box3(a):
    p = np.pad(a, 1, mode="edge")
    return sum(
        p[1 + dy:1 + dy + a.shape[0], 1 + dx:1 + dx + a.shape[1]]
        for dy in (-1, 0, 1)
        for dx in (-1, 0, 1)
    ) / 9.0


def main(path):
    img = load_linear(path)
    mask = img > 1.0  # at least one sun of caustic irradiance
    if mask.sum() < 100:
        print(f"{path}: caustic mask empty ({mask.sum()} px)")
        return
    hp = img - box3(img)
    vals = hp[mask]
    # Normalize by the local mean so the number is comparable across exposures.
    print(
        f"{path}: mask={mask.sum()} px mean={img[mask].mean():.3f} "
        f"highpass_std={vals.std():.4f} highpass_std/mean={vals.std() / img[mask].mean():.4f} "
        f"p99={np.percentile(img[mask], 99):.3f}"
    )


if __name__ == "__main__":
    for p in sys.argv[1:]:
        main(p)
