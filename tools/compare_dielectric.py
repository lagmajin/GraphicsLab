"""Compare single and split dielectric history on identical linear EXRs."""
import argparse
import json
from pathlib import Path

from compare_sequences import log_rgb, np, read, sequence


def compare(single, split, reference):
    runs = [json.loads((p/"run.json").read_text(encoding="utf-8-sig"))
            for p in (single, split, reference)]
    a, b, ref = runs
    for key in ("frames", "start", "width", "height", "fps", "integrator", "backend"):
        if a[key] != b[key] or a[key] != ref[key]:
            raise ValueError(f"Mismatched {key}")
    if len({run["inputs"][0]["sha256"] for run in runs}) != 1:
        raise ValueError("Input scenes differ")
    if (a.get("splitDielectric") or not a.get("specularMotion") or not b.get("splitDielectric")
            or a["varianceHistoryGuide"] != b["varianceHistoryGuide"]
            or a["seed"] != b["seed"] or a["samples"] != b["samples"]
            or a["frames"] < 2 or a["seed"] == ref["seed"] or ref["samples"] <= a["samples"]):
        raise ValueError("Expected paired single/split and independent higher-spp reference")
    dirs = [single/"raw", split/"raw", reference/"raw", single/"denoised", split/"denoised",
            split/"reflection_motion", split/"transmission_motion", split/"reflection_raw",
            split/"transmission_raw", split/"reflection_filtered", split/"transmission_filtered"]
    files = [sequence(p) for p in dirs]
    indices = range(a["start"], a["start"]+a["frames"])
    if any(sorted(f) != list(indices) for f in files):
        raise ValueError("Incomplete sequence")
    sums = np.zeros((2, 4), np.float64)
    previous = None
    pixels = pairs = both = distinct = 0
    for i in indices:
        images = [read(f[i]) for f in files]
        if any(im.shape != (a["height"], a["width"], 3) for im in images):
            raise ValueError(f"Invalid image dimensions at frame {i}")
        baseline, raw, truth, old, new, rm, tm, rr, tr, rf, tf = images
        if not np.array_equal(raw, baseline):
            raise ValueError(f"Unmatched raw input at frame {i}")
        np.testing.assert_allclose(rr+tr, raw, rtol=2e-6, atol=1e-6)
        np.testing.assert_array_equal(rf+tf, new)
        region = rm[..., 2] >= 0
        pixels += int(region.sum())
        residuals = []
        for j, image in enumerate((old, new)):
            e = image - truth
            l = log_rgb(image) - log_rgb(truth)
            residuals.append((e, l))
            for k, residual in enumerate((e, l)):
                sums[j, k*2] += np.abs(residual[region]).sum(dtype=np.float64)
                if previous is not None:
                    delta = residual - previous[j][k]
                    sums[j, k*2+1] += np.abs(delta[region]).sum(dtype=np.float64)
        if previous is not None:
            pairs += int(region.sum())
            ok = (rm[..., 2] > 0) & (tm[..., 2] > 0)
            both += int(ok.sum())
            distinct += int((np.linalg.norm(rm[ok, :2]-tm[ok, :2], axis=1) > .25).sum())
        previous = residuals
    if not pairs:
        raise ValueError("No glass pixels after the initial frame")
    means = sums / (3*np.array([pixels, pairs, pixels, pairs]))
    names = ("linear_mae", "delta_linear_mae", "log_mae", "delta_log_mae")
    return dict(frames=a["frames"], samples=a["samples"], reference_samples=ref["samples"],
                seed=a["seed"], reference_seed=ref["seed"], glass_pixels=pixels,
                both_valid=both/pairs, fraction_over_quarter_pixel=distinct/both if both else None,
                single=dict(zip(names, means[0].tolist())), split=dict(zip(names, means[1].tolist())),
                reduction_percent={k: float(100*(1-y/x)) if x else None for k, x, y in zip(names, *means)})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("single", "split", "reference"):
        parser.add_argument(key, type=Path)
    args = parser.parse_args()
    result = compare(args.single, args.split, args.reference)
    (args.split/"comparison.json").write_text(json.dumps(result, indent=2, allow_nan=False))
    print(result["reduction_percent"])
