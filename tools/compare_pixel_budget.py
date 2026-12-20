"""Compare fixed and adaptive per-pixel budgets with a matched independent reference."""
import argparse
import json
from pathlib import Path
from compare_sequences import log_rgb, np, read, sequence
from hdr_sequence import validate_pixel_budget


def metadata(folder):
    return json.loads((folder/"run.json").read_text(encoding="utf-8-sig"))


def budget_changes(folder, frames, average, shape):
    """Absolute change in camera paths per screen pixel between adjacent frames."""
    files = sequence(folder / "pixel_budget")
    if sorted(files) != list(frames):
        raise ValueError("Mismatched budget frame range")
    last = None
    total = changed = 0
    for i in frames:
        budget = read(files[i])
        if budget.shape != shape:
            raise ValueError("Budget resolution mismatch")
        validate_pixel_budget(budget, average)
        n = budget[..., 0]
        if last is not None:
            total += np.abs(n-last).sum(dtype=np.float64)
            changed += np.count_nonzero(n != last)
        last = n
    count = (len(frames)-1)*shape[0]*shape[1]
    return dict(mean_abs_delta_spp=float(total/count), changed_fraction=float(changed/count))


def compare(fixed, adaptive, reference, temporal=False):
    a, b, ref = [metadata(d) for d in (fixed, adaptive, reference)]
    if temporal:
        if not (a.get("adaptivePixels") and not a.get("temporalPixels")
                and b.get("adaptivePixels") and b.get("temporalPixels")):
            raise ValueError("Supply spatial then temporal adaptive runs")
    elif (a.get("adaptivePixels") or a.get("indirectBudget")
          or not (b.get("adaptivePixels") or b.get("indirectBudget"))):
        raise ValueError("Supply fixed then adaptive run")
    for key in ("width", "height", "start", "frames", "fps", "backend", "integrator"):
        if not a[key] == b[key] == ref[key]:
            raise ValueError(f"Mismatched {key}")
    for key in ("seed", "samples", "varianceHistoryGuide", "splitDielectric", "specularMotion"):
        if a.get(key) != b.get(key):
            raise ValueError(f"Mismatched {key}")
    if (a.get("dielectricSampling") or "").lower() != (b.get("dielectricSampling") or "").lower():
        raise ValueError("Different dielectric sampler")
    if len({r["inputs"][0]["sha256"] for r in (a,b,ref)}) != 1:
        raise ValueError("Different scenes")
    geometry = [next((i["sha256"] for i in r["inputs"] if i["file"] == "scene_generated.bin"), None)
                for r in (a, b, ref)]
    if len(set(geometry)) != 1:
        raise ValueError("Different compiled scene geometry")
    if (ref["seed"] == b["seed"] or ref["samples"] <= b["samples"] or b["frames"] < 2
            or not all(r["linear"] for r in (a,b,ref))):
        raise ValueError("Require linear sequences with independent higher-spp reference")
    layers = ["raw"]
    if all((d/"denoised").is_dir() for d in (fixed, adaptive)):
        layers.append("denoised")
    directories = [fixed/k for k in layers] + [adaptive/k for k in layers]
    files = [sequence(p) for p in directories] + [sequence(reference/"raw"), sequence(adaptive/"pixel_budget")]
    masks = sequence(adaptive/"reflection_motion") if b["splitDielectric"] else None
    frames = range(b["start"], b["start"]+b["frames"])
    if any(sorted(f) != list(frames) for f in files+([masks] if masks else [])):
        raise ValueError("Mismatched frame range")
    sums, counts, allocations = {}, {}, {}
    history = {}
    hist = np.zeros(129, np.int64)
    for i in frames:
        truth, budget = read(files[-2][i]), read(files[-1][i])
        if budget.shape != truth.shape or truth.shape != (b["height"],b["width"],3):
            raise ValueError("Resolution mismatch")
        validate_pixel_budget(budget, b["samples"], indirect=b.get("indirectBudget", False))
        n = budget[...,0].astype(int)
        hist += np.bincount(n.ravel(), minlength=129)
        regions = {"full": np.ones(n.shape, bool)}
        if masks:
            glass = read(masks[i])[...,2] >= 0
            regions.update(glass=glass, other=~glass)
        for key, mask in regions.items():
            counts.setdefault(key, np.zeros(2, np.int64))
            counts[key] += [mask.sum(), mask.sum() if i != frames.start else 0]
            allocations[key] = allocations.get(key, 0) + int(n[mask].sum())
        for j, fileset in enumerate(files[:-2]):
            image = read(fileset[i])
            if image.shape != truth.shape:
                raise ValueError("Image size mismatch")
            errors = image - truth, log_rgb(image)-log_rgb(truth)
            for region, mask in regions.items():
                metrics = sums.setdefault(region, np.zeros((len(directories),5),np.float64))
                for k, e in enumerate(errors):
                    metrics[j,2*k] += np.abs(e[mask]).sum(dtype=np.float64)
                    if j in history:
                        metrics[j,2*k+1] += np.abs(e[mask]-history[j][k][mask]).sum(dtype=np.float64)
                metrics[j,4] += errors[0][mask].sum(dtype=np.float64)
            history[j] = errors
    report = {k:b[k] for k in ("backend","seed","samples","frames","width","height")}
    report.update(reference_samples=ref["samples"], reference_seed=ref["seed"],
                  histogram={int(i):int(hist[i]) for i in np.nonzero(hist)[0]},
                  output_ms=[r.get("rawOutputIntervalMs") for r in (a,b)])
    names = ["linear_mae","delta_linear_mae","log_mae","delta_log_mae","mean_rgb_bias"]
    for region, metrics in sums.items():
        total, pairs = counts[region]
        if not pairs:
            continue
        row = dict(mean_spp=float(allocations[region]/total))
        means = metrics/(3*np.array([total,pairs,total,pairs,total]))
        for j, layer in enumerate(layers):
            x, y = means[j], means[j+len(layers)]
            row[layer] = dict(fixed=dict(zip(names,x.tolist())), adaptive=dict(zip(names,y.tolist())),
                              reduction_percent={k:float(100*(1-w/v)) if v else None
                                                 for k,v,w in zip(names[:4],x,y)})
        report[region] = row
    if temporal:
        report["budget_changes"] = {
            mode: budget_changes(folder, frames, b["samples"], truth.shape)
            for mode, folder in (("spatial", fixed), ("temporal", adaptive))}
        for region in ("full", "glass", "other"):
            for layer in layers:
                if region in report:
                    data = report[region][layer]
                    data["spatial"] = data.pop("fixed")
                    data["temporal"] = data.pop("adaptive")
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("fixed","adaptive","reference"):
        parser.add_argument(name, type=Path)
    parser.add_argument("--temporal", action="store_true", help="Compare spatial vs temporal budgets")
    args = parser.parse_args()
    report = compare(args.fixed, args.adaptive, args.reference, args.temporal)
    (args.adaptive/"pixel_comparison.json").write_text(json.dumps(report, indent=2, allow_nan=False))
    for region in ("full","glass","other"):
        if region in report:
            row = report[region]
            print(region, round(row["mean_spp"],3), {k:np.round(list(row[k]["reduction_percent"].values()),3)
                                                  for k in ("raw","denoised") if k in row})
