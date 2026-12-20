"""Stream matched EXRs to compare specular AA on arbitrary generic scenes."""
import argparse
import json
from pathlib import Path
from compare_sequences import errors, np, read, sequence


def metadata(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def validate(root):
    runs = {}
    shared = None
    for mode in ("off", "on", "reference"):
        run = metadata(root/mode/"run.json")
        scene = metadata(root/mode/"scene.json")
        if scene.pop("specularAA", True) is not (mode=="on"):
            raise ValueError(f"Unexpected specularAA setting in {mode}")
        # The first hash is the input scene JSON, compared structurally above.
        signature = (scene,run["inputs"][1:],
                     [run[k] for k in ("backend","integrator","width","height","fps","frames","start")])
        if shared is not None and signature != shared:
            raise ValueError(f"Unmatched scene, assets or render settings in {mode}")
        if not run["linear"] or run["frames"]<2:
            raise ValueError("Need two or more linear frames")
        shared = signature
        runs[mode] = run
    if any(runs["on"][k]!=runs["off"][k] for k in ("seed","samples")):
        raise ValueError("Use paired seeds and equal sample budgets for on/off")
    if (runs["reference"]["seed"]==runs["on"]["seed"] or
            runs["reference"]["samples"]<=runs["on"]["samples"]):
        raise ValueError("Reference needs a separate seed and more samples")
    return runs


def compare(root, filtered=False):
    runs = validate(root)
    source = "denoised" if filtered else "raw"
    refs = sequence(root/"reference"/"raw")
    result = {}
    for mode in ("off","on"):
        run = runs[mode]
        frames = sequence(root/mode/source)
        if frames.keys()!=refs.keys() or sorted(frames)!=list(range(run["start"],run["start"]+run["frames"])):
            raise ValueError(f"Unmatched frame range for {mode}")
        previous_log = previous = None
        records = []
        for i in sorted(refs):
            ref = read(refs[i])
            a = read(frames[i])
            if a.shape[:2] != (run["height"],run["width"]):
                raise ValueError(f"Resolution mismatch for {frames[i]}")
            row,previous_log = errors(a,ref,previous_log)
            residual = a-ref
            row["delta_mae"] = None if previous is None else float(
                np.abs(residual-previous).mean(dtype=np.float64))
            row["mean_rgb"] = float(a.mean(dtype=np.float64))
            row["reference_mean_rgb"] = float(ref.mean(dtype=np.float64))
            previous = residual
            records.append(row)
        result[mode] = {k:float(np.mean([r[k] for r in records if r[k] is not None]))
                        for k in records[0]}
    reduction = {k:100*(1-result["on"][k]/result["off"][k]) if result["off"][k] else None
                 for k in ("linear_mae","delta_mae","log_mae","delta_log_mae")}
    return dict(source=source,reference="raw",frames=len(refs),samples=runs["on"]["samples"],
                reference_samples=runs["reference"]["samples"],metrics=result,reduction_percent=reduction)


if __name__=="__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root",type=Path,help="Parent of off, on and reference run folders")
    parser.add_argument("--denoised",action="store_true",help="Compare denoised outputs to the raw reference")
    args = parser.parse_args()
    report = compare(args.root,args.denoised)
    path = args.root/("comparison_"+report["source"]+".json")
    path.write_text(json.dumps(report,indent=2))
    print(path,report["reduction_percent"])
