"""GPU regression for path guiding, independent of resampling/denoising."""
import argparse
import json
from pathlib import Path
import subprocess

from compare_sequences import np, read, sequence
from hdr_sequence import validate_pixel_budget


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    backend = parser.add_mutually_exclusive_group()
    backend.add_argument("--dxr", action="store_true")
    backend.add_argument("--vulkan", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    device = ["-Dxr"] if args.dxr else ["-Vulkan"] if args.vulkan else []

    def render(name, spp, seed, *flags):
        folder = (args.output / name).resolve()
        subprocess.run(["pwsh", "-NoProfile", "-File", "tools/render_sequence.ps1",
                        "-Scene", "cc0_gallery", "-Width", "256", "-Height", "144",
                        "-Samples", str(spp), "-Frames", "12", "-Seed", str(seed),
                        "-Exr", "-IndirectOnly", "-NoDenoise", "-FramesOnly",
                        "-OutDir", str(folder), *device, *flags], check=True)
        files = sequence(folder / "raw")
        if len(files) != 12:
            raise AssertionError("incomplete sequence")
        if "-IndirectBudget" in flags:
            budgets = sequence(folder / "pixel_budget")
            if budgets.keys() != files.keys():
                raise AssertionError("missing allocation diagnostics")
            changed = 0
            for path in budgets.values():
                rgb = read(path)
                validate_pixel_budget(rgb, spp, indirect=True)
                changed += np.count_nonzero(rgb[..., 0] != spp)
            if not changed:
                raise AssertionError("no samples redistributed")
        return np.stack([read(files[i]) for i in sorted(files)]).astype(np.float64)

    reference = render("reference", 96, 91)
    baseline = render("baseline", 4, 43)
    zero = render("zero", 4, 43, "-RefineGuide", "-GuideStrength", "0")
    np.testing.assert_allclose(zero, baseline, atol=1e-5, rtol=1e-4)
    guided = render("guided", 4, 43, "-PathGuiding")
    if np.array_equal(guided[0], baseline[0]):
        raise AssertionError("warm-up failed to train the first frame")
    split = render("split", 4, 43, "-RefineGuide")
    if np.array_equal(split[-1], guided[-1]):
        raise AssertionError("directional refinement never affected sampling")
    adaptive = render("adaptive", 4, 43, "-RefineGuide", "-IndirectBudget")
    guided2 = render("guided2", 2, 43, "-PathGuiding")
    adaptive2 = render("adaptive2", 2, 43, "-RefineGuide", "-IndirectBudget")
    report = {}
    for mode, frames in [("baseline", baseline), ("guided", guided), ("split", split),
                         ("adaptive", adaptive), ("guided2", guided2), ("adaptive2", adaptive2)]:
        error = np.log1p(frames) - np.log1p(reference)
        report[mode] = dict(log_rmse=float(np.sqrt(np.mean(error**2))),
                            temporal_rmse=float(np.sqrt(np.mean(np.diff(error, axis=0)**2))),
                            relative_mean=float(frames.mean()/reference.mean()-1))
    text = json.dumps(report, indent=2)
    print(text)
    (args.output / "metrics.json").write_text(text+"\n", encoding="utf-8")
    if any(abs(row["relative_mean"]) >= .02 for row in report.values()):
        raise AssertionError("guided energy drift exceeds 2%")
    for k in ("log_rmse", "temporal_rmse"):
        if not (report["adaptive"][k] < report["guided"][k] < report["baseline"][k]
                and report["adaptive2"][k] < report["guided2"][k]):
            raise AssertionError(f"{k} did not improve on the fixed gallery")


if __name__ == "__main__":
    main()
