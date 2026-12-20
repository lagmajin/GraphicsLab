"""Compare ShaderLab white furnace EXRs to independent Mitsuba BSDF sampling."""
import argparse
import json
from pathlib import Path

import mitsuba as mi
import numpy as np


def reference(kind, rough):
    if kind == 2:
        bsdf = mi.load_dict(dict(type="roughconductor", material="none",
                                 distribution="ggx", alpha=rough**2))
    else:
        bsdf = mi.load_dict(dict(type="roughplastic", distribution="ggx",
                                 int_ior=1.5, ext_ior=1., alpha=rough**2,
                                 diffuse_reflectance=float(kind)))
    count = 65536
    i = np.arange(count, dtype=np.float64)
    uv = mi.Point2f((i+.5)/count, (i*.618033988749895) % 1)
    si = mi.SurfaceInteraction3f()
    values = []
    for mu in [.1, .35, .7, 1.]:
        si.wi = mi.Vector3f(float(np.sqrt(1-mu*mu)), 0., mu)
        sample, weight = bsdf.sample(mi.BSDFContext(), si, mi.Float((i*.41421356237)%1), uv)
        values.append(np.asarray(weight[0]).mean(dtype=np.float64))
    return np.array(values)


def load(folder, mode):
    run = json.loads((folder/"run.json").read_text(encoding="utf-8-sig"))
    if not run["whiteFurnace"] or run["bsdfMode"] != mode:
        raise ValueError(f"Expected {mode} furnace in {folder}")
    image = np.asarray(mi.Bitmap(str(next((folder/"raw").glob("*.exr")))))
    if image.shape != (80, run["width"], 3) or not np.isfinite(image).all() or image.min()<0:
        raise ValueError("Invalid furnace data")
    return image.mean(axis=1, dtype=np.float64).reshape(5,4,4,3)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folders", type=Path, nargs=3, metavar="RUN")
    parser.add_argument("--variant", default="cuda_ad_rgb")
    args = parser.parse_args()
    mi.set_variant(args.variant)
    legacy, single, multi = [load(folder, mode) for folder, mode in
                             zip(args.folders, ("legacy","single","multi"))]
    errors = []
    for kind in (0, 1, 2):
        expected = np.stack([reference(kind, r) for r in (.25,.5,.65,1.)])
        delta = abs(expected-single[kind,:,:,0]).max()
        print("material", kind, "Mitsuba range", expected.min(), expected.max(),
              "max single-scatter difference", delta)
        # White plastic uses different substrate transport in the two renderers.
        if kind != 1:
            errors.append(delta)
    white = multi[1:3]
    print("legacy white max", legacy[1].max(), "multi white", white.min(), white.max())
    print("rough copper at normal incidence", single[3,-1,-1], multi[3,-1,-1])
    if (max(errors) > .008 or abs(white-1).max() > .008 or multi.max() > 1.008
            or not np.all(multi[3,-1,-1] > single[3,-1,-1])):
        raise SystemExit("Furnace regression")


if __name__ == "__main__":
    main()
