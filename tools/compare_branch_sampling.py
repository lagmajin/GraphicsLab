"""Evaluate dielectric allocation modes on a common glass mask and independent reference."""
import argparse
import json
from pathlib import Path
from compare_sequences import np, read, sequence, log_rgb
from hdr_sequence import validate_branch_prior, validate_pixel_budget


def metadata(path):
    return json.loads((path/"run.json").read_text(encoding="utf-8-sig"))


def validate(runs, ref):
    base = runs[0]
    for item in [*runs, ref]:
        for key in ("frames", "fps", "width", "height", "start", "integrator", "backend"):
            if item[key] != base[key]:
                raise ValueError(f"Unmatched {key}")
        if not item["linear"] or item["inputs"][0]["sha256"] != base["inputs"][0]["sha256"]:
            raise ValueError("Require matched scene and linear frames")
    for item in runs:
        if not item.get("splitDielectric"):
            raise ValueError("Require split dielectric runs")
        for key in ("samples", "seed", "varianceHistoryGuide"):
            if item[key] != base[key]:
                raise ValueError(f"Unmatched {key}")
    if ref["seed"] == base["seed"] or ref["samples"] <= base["samples"] or base["frames"] < 2:
        raise ValueError("Require independent higher-spp reference and at least two frames")


def evaluate(folder, run, reference, mask_files):
    names = ["raw", "denoised", "reflection_motion"]
    if run.get("dielectricSampling"):
        names += ["reflection_stats", "transmission_stats"]
    if (run.get("dielectricSampling") or "").lower() == "temporal":
        names.append("branch_prior")
    if run.get("adaptivePixels"):
        names.append("pixel_budget")
    files = {key: sequence(folder/key) for key in names}
    indices = range(run["start"], run["start"]+run["frames"])
    if any(sorted(f) != list(indices) for f in [*files.values(), reference, mask_files]):
        raise ValueError("Frame range mismatch")
    sums = np.zeros((2, 5), np.float64)
    previous = None
    total = pairs = complete = 0
    current_valid = np.zeros(2, np.int64)
    matched = np.zeros(2, np.int64)
    supported = np.zeros(2, np.int64)
    changed_odds = 0
    maximum = 128 if run.get("adaptivePixels") else run["samples"]
    hist = np.zeros(maximum+1, np.int64)
    for i in indices:
        truth = read(reference[i])
        mask = read(mask_files[i])[..., 2] >= 0
        if not np.array_equal(mask, read(files["reflection_motion"][i])[..., 2] >= 0):
            raise ValueError("Different primary coverage")
        if truth.shape != (run["height"], run["width"], 3) or truth.shape[:2] != mask.shape:
            raise ValueError("Resolution mismatch")
        total += int(mask.sum())
        if previous is not None:
            pairs += int(mask.sum())
        if "reflection_stats" in files:
            r, t = (read(files[key][i]) for key in ("reflection_stats", "transmission_stats"))
            for stats in (r, t):
                count = stats[..., 1]
                if (stats.shape != truth.shape or (stats < 0).any() or (count != np.floor(count)).any()
                        or not np.array_equal(stats[..., 2], count >= 2)
                        or np.any(stats[..., 0][count < 2] != 0)):
                    raise ValueError("Invalid branch moments")
            n = r[..., 1]+t[..., 1]
            budget = run["samples"]
            if "pixel_budget" in files:
                allocation = read(files["pixel_budget"][i])
                validate_pixel_budget(allocation, budget)
                budget = allocation[..., 0]
            if np.any(n > budget):
                raise ValueError("Exceeded camera sample budget")
            full = mask & (n == budget)
            complete += int(full.sum())
            hist += np.bincount(r[..., 1][full].astype(int), minlength=len(hist))
            local = np.column_stack((r[mask, 1], t[mask, 1])) >= 2
            if previous is not None:
                current_valid += local.sum(axis=0)
            if "branch_prior" in files:
                prior = read(files["branch_prior"][i])
                if prior.shape != truth.shape:
                    raise ValueError("Prior dimensions differ")
                validate_branch_prior(prior, maximum, previous is None)
                if previous is not None:
                    from_prior = prior[mask, :2] >= 2
                    matched += from_prior.sum(axis=0)
                    supported += (from_prior | local).sum(axis=0)
                    changed_odds += int((prior[mask, 2] != 1).sum())
        residuals = []
        for j, key in enumerate(names[:2]):
            image = read(files[key][i])
            if image.shape != truth.shape:
                raise ValueError("Resolution mismatch")
            residuals.append((image-truth, log_rgb(image)-log_rgb(truth)))
            for k, e in enumerate(residuals[-1]):
                sums[j, 2*k] += np.abs(e[mask]).sum(dtype=np.float64)
                if previous is not None:
                    sums[j, 2*k+1] += np.abs((e-previous[j][k])[mask]).sum(dtype=np.float64)
            sums[j, 4] += residuals[-1][0][mask].sum(dtype=np.float64)
        previous = residuals
    if not pairs:
        raise ValueError("No dielectric region to measure")
    values = sums / (3*np.array([total, pairs, total, pairs, total]))
    metrics = ["linear_mae", "delta_linear_mae", "log_mae", "delta_log_mae", "mean_rgb_bias"]
    result = {key: dict(zip(metrics, row.tolist())) for key, row in zip(names, values)}
    result.update(mode=run.get("dielectricSampling") or "Fresnel", glass_pixels=total)
    if "reflection_stats" in files:
        result["local_valid_rt"] = (current_valid/pairs).tolist()
    if "branch_prior" in files:
        result.update(previous_valid_rt=(matched/pairs).tolist(),
                      either_valid_rt=(supported/pairs).tolist(),
                      initial_odds_changed=changed_odds/pairs)
    if complete:
        result.update(full_coverage_pixels=complete, reflection_counts=hist.tolist(),
                      mean_reflection_samples=float(hist @ np.arange(len(hist)) / complete),
                      zero_reflection_fraction=float(hist[0]/complete))
    return result


def compare(folders, reference):
    runs = [metadata(folder) for folder in folders]
    ref = metadata(reference)
    validate(runs, ref)
    masks = sequence(folders[0]/"reflection_motion")
    refs = sequence(reference/"raw")
    results = [evaluate(folder, run, refs, masks) for folder, run in zip(folders, runs)]
    for result in results[1:]:
        for key in ("raw", "denoised"):
            result[key+"_reduction_percent"] = {
                k: 100*(1-result[key][k]/v) if v else None
                for k, v in results[0][key].items() if k.endswith("mae")}
    info = {k:runs[0][k] for k in ("samples","seed","frames","width","height","backend")}
    return dict(**info, reference_samples=ref["samples"], reference_seed=ref["seed"],
                runs={str(p):r for p,r in zip(folders, results)})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("variants", type=Path, nargs="+")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    data = compare([args.baseline, *args.variants], args.reference)
    args.out.write_text(json.dumps(data, indent=2, allow_nan=False))
    for name, row in data["runs"].items():
        print(name, row.get("raw_reduction_percent", {}), row.get("denoised_reduction_percent", {}))
