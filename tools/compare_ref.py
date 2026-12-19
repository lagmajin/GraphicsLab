"""Compare a capture against the Mitsuba reference numerically.

The first image is the reference: its darkest floor spot (the ball's shadow)
defines the center. Every image is then measured in radial bins around that
center, so a missing shadow or a missing caustic shows up as a single number.

Run with the bundled venv:
  .\\tools\\mitsuba-venv\\Scripts\\python.exe .\\tools\\compare_ref.py captures\\mitsuba_ref.png captures\\ours.png
"""
import sys

import mitsuba as mi
import numpy as np

mi.set_variant("scalar_rgb")

BINS = (5, 10, 20, 30, 40, 50, 70, 100)


def load_luminance(path):
    bmp = mi.Bitmap(path).convert(mi.Bitmap.PixelFormat.RGB, mi.Struct.Type.Float32)
    a = np.array(bmp, dtype=np.float64)[..., :3]
    return a[..., 0] * 0.2126 + a[..., 1] * 0.7152 + a[..., 2] * 0.0722


def spot_center(lum):
    h, w = lum.shape
    floor = lum[int(h * 0.45):]
    ys, xs = np.where(floor < 0.55 * np.median(floor))
    return xs.mean(), ys.mean() + int(h * 0.45)


def main(paths):
    ref = load_luminance(paths[0])
    cx, cy = spot_center(ref)
    print(f"reference spot center: x={cx:.1f} y={cy:.1f}")
    for path in paths:
        lum = load_luminance(path)
        h, w = lum.shape
        yy, xx = np.mgrid[0:h, 0:w]
        r = np.hypot(xx - cx, yy - cy)
        floor = (yy > int(h * 0.45)) & (r > BINS[-1])
        bg = np.median(lum[floor])
        bins = " ".join(
            f"r<{lim}:{lum[(r < lim) & (yy > int(h * 0.45))].mean() / bg:.3f}"
            for lim in BINS
        )
        print(f"{path}\n  bg={bg:.3f} max={lum.max():.3f} {bins}")


if __name__ == "__main__":
    main(sys.argv[1:])
