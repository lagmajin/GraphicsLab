"""GPU regression for diffuse reconnection. Run from the repository root."""
import argparse
import json
from pathlib import Path
import subprocess

from compare_sequences import np, read, sequence


def metrics(frames, reference):
    # Discard the cold frame. Measure frame differences of errors, so camera
    # motion present in the high-spp image is not itself counted as noise.
    error = np.log1p(frames[1:]) - np.log1p(reference[1:])
    return dict(log_rmse=float(np.sqrt(np.mean(error**2))),
                temporal_rmse=float(np.sqrt(np.mean(np.diff(error, axis=0)**2))),
                relative_mean=float(frames[1:].mean()/reference[1:].mean()-1))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    backend = parser.add_mutually_exclusive_group()
    backend.add_argument("--dxr", action="store_true")
    backend.add_argument("--vulkan", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    device = ["-Dxr"] if args.dxr else ["-Vulkan"] if args.vulkan else []

    def render(name, spp, seed, *options):
        folder = (args.output / name).resolve()
        subprocess.run(["pwsh", "-NoProfile", "-File", "tools/render_sequence.ps1",
                        "-Scene", "cc0_gallery", "-Width", "256", "-Height", "144",
                        "-Samples", str(spp), "-Frames", "8", "-Seed", str(seed),
                        "-Exr", "-IndirectOnly", "-NoDenoise", "-FramesOnly",
                        "-OutDir", str(folder), *device, *options], check=True)
        files = sequence(folder / "raw")
        if len(files) != 8:
            raise AssertionError("incomplete sequence")
        return np.stack([read(files[i]) for i in sorted(files)]).astype(np.float64)

    ref = render("reference", 96, 91)
    base = render("baseline", 4, 43)
    if ref.mean() <= 0 or np.min(ref) < 0:
        raise AssertionError("invalid reference")
    results = {"baseline": metrics(base, ref)}
    for name, n in [("temporal", 0), ("spatial_temporal", 4)]:
        frames = render(name, 4, 43, "-RestirGI", "-GiNeighbors", str(n))
        np.testing.assert_allclose(frames[0], base[0], rtol=1e-4, atol=1e-5)
        results[name] = metrics(frames, ref)
        if abs(results[name]["relative_mean"]) > .03:
            raise AssertionError(f"{name} drift exceeds 3%")
    report = json.dumps(results, indent=2)
    print(report)
    (args.output / "metrics.json").write_text(report + "\n", encoding="utf-8")
    for k in ("log_rmse", "temporal_rmse"):
        if not results["spatial_temporal"][k] < results["temporal"][k] < results["baseline"][k]:
            raise AssertionError(f"{k} did not improve on the gallery sequence")


if __name__ == "__main__":
    main()
