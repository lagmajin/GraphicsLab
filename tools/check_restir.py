"""Opt-in GPU regression for the generic renderer. Run from the repository root."""
import argparse
import json
from pathlib import Path
import subprocess

from compare_sequences import np, read, sequence


def compare(reference, candidate, tolerance, *, mean_only=False):
    paths = [sequence(folder / "raw") for folder in (reference, candidate)]
    if paths[0].keys() != paths[1].keys():
        raise AssertionError("frame sets differ")
    absolute = energy = signed = squared = 0.0
    elements = 0
    for index in paths[0]:
        a, b = (read(frames[index]).astype(np.float64) for frames in paths)
        if a.shape != b.shape:
            raise AssertionError("resolution mismatch")
        energy += np.abs(a).sum()
        absolute += np.abs(a - b).sum()
        signed += (b - a).sum()
        squared += np.square(np.log1p(np.maximum(b, 0)) - np.log1p(np.maximum(a, 0))).sum()
        elements += a.size
    if not energy:
        raise AssertionError("empty reference")
    print(candidate.name, "relative L1", absolute / energy, "relative mean drift", signed / energy)
    if (abs(signed) if mean_only else absolute) > tolerance * energy:
        raise AssertionError(candidate.name)
    return np.sqrt(squared / elements)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--dxr", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)

    def render(name, scene, *flags, samples=4):
        folder = (args.output / name).resolve()
        subprocess.run(["pwsh", "-NoProfile", "-File", "tools/render_sequence.ps1",
                        "-Scene", scene, "-Width", "256", "-Height", "144",
                        "-Samples", str(samples), "-Frames", "6", "-Seed", "43",
                        "-Exr", "-NoDenoise", "-FramesOnly", "-OutDir", str(folder),
                        *flags], check=True)
        info = json.loads((folder / "run.json").read_text(encoding="utf-8-sig"))
        print(name, info["rawOutputIntervalMs"], "ms/output")
        return folder

    hw = ["-Dxr"] if args.dxr else []
    ref = render("full", "many_lights")
    if hw:
        compare(ref, render("hardware", "many_lights", *hw), .001)
    compare(ref, render("sampled", "many_lights", "-RestirDI", *hw), .04, mean_only=True)
    flags = ["-RestirDI", *hw]
    exact = [*flags, "-RestirVisibility"]
    cached = [*flags, "-LightBVH", "-VisibilityCache"]
    baseline = compare(ref, render("per_candidate", "many_lights", *exact), .02, mean_only=True)
    accelerated = compare(ref, render("tree_cache", "many_lights", *cached), .02, mean_only=True)
    if accelerated >= baseline:
        raise AssertionError("expected reduced gallery noise")

    def count_rays(name, options):
        folder = render(name, "many_lights", *options, "-DiRayCounts")
        values = np.stack([read(path) for path in sequence(folder / "raw").values()])
        main_rays, prepass, hits = values.mean(axis=(0, 1, 2), dtype=np.float64)
        print(name, main_rays, "main", prepass, "prepass", hits, "cache lookups/pixel")
        if "-VisibilityCache" in options and (hits <= 0 or prepass <= 0):
            raise AssertionError("cache not populated")
        return main_rays + prepass

    before = count_rays("rays_exact", exact)
    after = count_rays("rays_cached", cached)
    if not 0 < after < before:
        raise AssertionError("expected fewer shadow rays including prepass")
    # A single point light must reduce to its exact contribution, even with
    # an ambient term and a stochastic sun sharing the direct-lighting loop.
    compare(render("mixed", "gltf_still_life", *hw),
            render("single", "gltf_still_life", "-RestirDI", *hw), .0001)

    # Validate individual continuous proposals, then their mixture with point
    # IDs. A missing conditional PMF can be invisible in a one-light test.
    for scene in ("environment_lights", "textured_lights"):
        backend = [] if scene == "environment_lights" else hw
        compare(render(scene + "_mis", scene, *backend),
                render(scene, scene, "-RestirDI", "-RestirVisibility", *backend),
                .02, mean_only=True)
    scene = "occluded_lights"
    reference = render("reference", scene, *hw, samples=96)
    compare(reference, render("occluded_cache", scene, *cached), .01, mean_only=True)
    plain = compare(reference, render("plain", scene, "-RestirDI", *hw),
                    .01, mean_only=True)
    visible = compare(reference, render("visible", scene, "-RestirDI",
                                        "-RestirVisibility", *hw), .01, mean_only=True)
    print("log-RGB RMSE without/with visibility", plain, visible)
    if visible >= plain:
        raise AssertionError("expected lower error for the fixed baffle scene")


if __name__ == "__main__":
    main()
