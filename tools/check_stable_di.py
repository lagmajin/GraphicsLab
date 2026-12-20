"""Compare raw linear HDR sequences on the many_lights benchmark."""
import argparse
import json
from pathlib import Path

from compare_sequences import log_rgb, np, read, sequence


def measure(paths):
    meta = [json.loads((p / "run.json").read_text(encoding="utf-8-sig")) for p in paths]
    ref, base, stable = meta
    if not (ref["samples"] > base["samples"] and ref["seed"] != base["seed"]
            and not base.get("stableDI") and stable["stableDI"]):
        raise ValueError("Need independent high-spp reference, baseline, stable run")
    for run in meta:
        if any(run.get(k) for k in ("diRayCounts", "ptRayCounts", "indirectClamp", "indirectOnly")):
            raise ValueError("Need full radiance without clamps")
        for k in ("scene", "width", "height", "frames", "start", "fps"):
            if run[k] != ref[k]:
                raise ValueError(k)
    for k in ("seed", "samples", "restirCandidates", "ptFilter", "ptNeighbors",
              "rgbGuiding", "indirectBudget", "visibilityCache", "lightBVH"):
        if stable.get(k) != base.get(k):
            raise ValueError(k)
    frames = [sequence(p / "raw") for p in paths]
    if not frames[0].keys() == frames[1].keys() == frames[2].keys():
        raise ValueError("Mismatched frames")
    for files in frames[1:]:
        tail, mse, dt, means = [], [], [], []
        previous = None
        for i in sorted(files):
            x, target = read(files[i]), read(frames[0][i])
            tail.append((x - target).max(axis=-1))
            error = log_rgb(x) - log_rgb(target)
            mse.append(np.mean(error ** 2))
            if previous is not None:
                dt.append(np.mean((error - previous) ** 2))
            previous = error
            means.append((x.mean(), target.mean()))
        a, b = np.mean(means, axis=0)
        yield dict(p99=np.percentile(tail, 99), p999=np.percentile(tail, 99.9),
                   p9999=np.percentile(tail, 99.99), maximum=np.max(tail),
                   rmse=np.sqrt(np.mean(mse)), temporal=np.sqrt(np.mean(dt)),
                   mean_shift=a/b-1)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runs", type=Path, nargs=3, metavar="RUN")
    baseline, stable = measure(parser.parse_args().runs)
    for result in (baseline, stable):
        print(json.dumps(result, default=float))
    if abs(stable["mean_shift"]) > .01 or any(
            stable[k] >= baseline[k] for k in ("p99", "rmse", "temporal")):
        raise SystemExit("Stable DI regression")
