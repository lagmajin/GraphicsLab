"""Compare warm CPU and CUDA filtering including host transfers on an existing shot."""
import argparse
import json
import time
from pathlib import Path

from compare_sequences import np, read, sequence
from hdr_sequence import SpatialFilter, temporal


def compare(root, count):
    layers = [sequence(root/name) for name in ("raw", "albedo", "normal", "primary_motion")]
    frames = sorted(layers[0])[:count]
    if count < 2 or len(frames) != count or any(f.keys() != layers[0].keys() for f in layers):
        raise ValueError("Need matching frames with surface guides and primary motion")
    report = dict(frames=count, timing="ms, median excluding first, no disk I/O")
    metrics = []
    with SpatialFilter("cpu") as cpu, SpatialFilter("cuda") as cuda:
        previous = {}
        histories = {}
        times = {"cpu": [], "cuda": []}
        last = None
        for i in frames:
            x, a, n, motion = [read(f[i]) for f in layers]
            report["resolution"] = list(x.shape[1::-1])
            for name, engine in (("cpu", cpu), ("cuda", cuda)):
                start = time.perf_counter()
                current = engine.filter_frame(x, (a, n))
                mid = time.perf_counter()
                histories[name] = current if last is None else temporal(
                    current, previous[name], histories[name], path=motion, previous_path=last, primary=True)
                times[name].append([(mid-start)*1000, (time.perf_counter()-start)*1000])
                previous[name] = current
            last = motion
            diff = np.abs(histories["cpu"]-histories["cuda"])
            metrics.append((diff.mean(dtype=np.float64), float(diff.max())))
    for name, samples in times.items():
        ms = np.median(samples[1:], axis=0)
        report[name] = dict(spatial=ms[0], with_temporal=ms[1], first_ms=samples[0])
    report["linear_mae"] = float(np.mean(metrics, axis=0)[0])
    report["max_abs"] = max(m[1] for m in metrics)
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--frames", type=int, default=8)
    args = parser.parse_args()
    print(json.dumps(compare(args.root, args.frames), indent=2, allow_nan=False))
