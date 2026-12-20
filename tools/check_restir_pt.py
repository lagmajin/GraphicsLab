"""Compare indirect EXRs against a higher-spp independent reference."""
import argparse
import json
from pathlib import Path

import numpy as np

from compare_sequences import log_rgb, read, sequence


def metrics(files, reference):
    spatial, temporal, total, truth = [], [], 0., 0.
    previous = None
    for index in sorted(reference):
        image = read(files[index])
        target = read(reference[index])
        if image.shape != target.shape:
            raise ValueError("Resolution mismatch")
        error = log_rgb(image) - log_rgb(target)
        chroma = error - error.mean(axis=-1, keepdims=True)
        spatial.append(np.mean(chroma ** 2))
        if previous is not None:
            temporal.append(np.mean((chroma - previous) ** 2))
        previous = chroma
        total += image.mean(dtype=np.float64)
        truth += target.mean(dtype=np.float64)
    if not temporal or truth <= 0:
        raise ValueError("Need at least two non-black reference frames")
    return np.sqrt(np.mean(spatial)), np.sqrt(np.mean(temporal)), total / truth - 1


def query_counts(path, expected_phase, baseline):
    run = json.loads((path / "run.json").read_text(encoding="utf-8-sig"))
    if not run.get("ptRayCounts") or run["ptReconnect"] != (expected_phase == 2):
        raise ValueError("Expected replay then reconnection counters")
    for key in ("scene", "samples", "seed", "width", "height", "frames",
                "start", "fps", "rgbGuiding", "indirectOnly", "restirCandidates"):
        if baseline[key] != run[key]:
            raise ValueError(key)
    if expected_phase == 2 and run["ptNeighbors"] != baseline["ptNeighbors"]:
        raise ValueError("Reconnect tap count mismatch")
    frames = sequence(path / "raw")
    if len(frames) != run["frames"] or len(frames) < 2:
        raise ValueError("Incomplete counters")
    counts = []
    for i in sorted(frames):
        image = read(frames[i])
        if (np.any(image < 0) or np.any(image != np.floor(image)) or
                np.any(image[:, :, 3 - expected_phase])):
            raise ValueError("Invalid query counts")
        counts.append(image.mean((0, 1), dtype=np.float64))
    if np.any(counts[0][1:]):
        raise ValueError("Unexpected first-frame history")
    result = np.mean(counts[1:], axis=0)
    if result[expected_phase] <= 0:
        raise ValueError("No reuse observed")
    print(path, "fresh %.3f replay %.3f reconnect %.3f" % tuple(result))
    return result.sum()


def edge_error(files, reference):
    # Strongest 5% of reference gradients in each axis, per frame.
    errors = []
    for i in sorted(reference):
        a, b = log_rgb(read(files[i])), log_rgb(read(reference[i]))
        for axis in (0, 1):
            target = np.diff(b, axis=axis)
            magnitude = np.linalg.norm(target, axis=-1)
            mask = magnitude >= np.percentile(magnitude, 95)
            errors.append(np.mean((np.diff(a, axis=axis)[mask] - target[mask]) ** 2))
    return np.sqrt(np.mean(errors))


def check_filter(paths):
    records = [json.loads((p / "run.json").read_text(encoding="utf-8-sig")) for p in paths]
    ref, base, filtered = records
    if not (ref["samples"] > base["samples"] and ref["seed"] != base["seed"]
            and base["ptReconnect"] and not base.get("ptFilter")
            and filtered["ptFilter"] and filtered["ptConfidence"]):
        raise ValueError("Expected independent reference, reconnect and filter runs")
    for run in records:
        if run.get("ptRayCounts") or not run["indirectOnly"]:
            raise ValueError("Expected indirect radiance")
        for k in ("scene", "frames", "start", "fps", "width", "height"):
            if run[k] != ref[k]:
                raise ValueError(k)
    for k in ("seed", "samples", "ptNeighbors", "rgbGuiding", "refineGuide",
              "indirectBudget", "guideStrength", "restirCandidates"):
        if base[k] != filtered[k]:
            raise ValueError(k)
    reference, original, result = [sequence(p / "raw") for p in paths]
    if not reference.keys() == original.keys() == result.keys():
        raise ValueError("Frame mismatch")
    stats = []
    for path, frames in zip(paths[1:], (original, result)):
        stats.append((*metrics(frames, reference), edge_error(frames, reference)))
        print(path, "chroma %.6f temporal %.6f mean shift %+.6f edge %.6f" % stats[-1])
    if (abs(stats[1][2]) > .01 or any(stats[1][k] >= stats[0][k] for k in (0, 1, 3))):
        raise SystemExit("PT filter regression on benchmark sequence")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--filter", action="store_true", help="reference, reconnect, filtered")
    parser.add_argument("runs", type=Path, nargs="+",
                        metavar="RUN", help="reference, luminance, RGB, RGB+PT")
    parser.add_argument("--queries", nargs=2, type=Path, metavar=("REPLAY", "RECONNECT"))
    args = parser.parse_args()
    if args.filter:
        if len(args.runs) != 3 or args.queries:
            parser.error("--filter needs three runs and no --queries")
        return check_filter(args.runs)
    if len(args.runs) != 4:
        parser.error("expected four runs")
    ref, base, rgb, pt = runs = [
        json.loads((path / "run.json").read_text(encoding="utf-8-sig"))
        for path in args.runs]
    for key in ("scene", "fps", "start", "frames", "indirectOnly"):
        if any(run[key] != ref[key] for run in runs):
            raise ValueError(key)
    if not (ref["indirectOnly"] and ref["samples"] > base["samples"] and
            ref["seed"] != base["seed"] and base["pathGuiding"] and
            not base.get("rgbGuiding") and not base.get("restirPT") and
            rgb["rgbGuiding"] and not rgb["restirPT"] and pt["rgbGuiding"]
            and pt["restirPT"]):
        raise ValueError("Unexpected reference or variants")
    for key in ("samples", "seed", "guideStrength", "refineGuide", "indirectBudget"):
        if not base[key] == rgb[key] == pt[key]:
            raise ValueError(key)
    if any(run.get("ptRayCounts") for run in runs):
        raise ValueError("Counters cannot be used as radiance")
    if args.queries:
        replay = query_counts(args.queries[0], 1, pt)
        reconnect = query_counts(args.queries[1], 2, pt)
        print(f"Main pass queries saved {1-reconnect/replay:.2%}")
        if reconnect >= replay:
            raise SystemExit("No reduction in query count")
    frames = [sequence(path / "raw") for path in args.runs]
    if any(files.keys() != frames[0].keys() for files in frames):
        raise ValueError("Frame mismatch")
    first = min(frames[0])
    # Different GPU variants can diverge on individual warm-up paths.
    # Check image-level agreement before the first history read.
    delta = read(frames[2][first]) - read(frames[3][first])
    if np.mean(np.abs(delta)) > .001 or np.mean(np.max(abs(delta), axis=-1) > 1e-5) > .02:
        raise SystemExit("Unexpected first-frame divergence")
    values = []
    for path, files in zip(args.runs[1:], frames[1:]):
        values.append(metrics(files, frames[0]))
        print(path, "chroma %.6f temporal %.6f mean shift %+.3f%%" %
              (*values[-1][:2], values[-1][2] * 100))
    if (abs(values[-1][2]) > .01 or
            any(values[-1][i] >= values[0][i] for i in range(2))):
        raise SystemExit("PT regression on benchmark sequence")


if __name__ == "__main__":
    main()
