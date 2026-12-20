"""Choose one measured camera-shutter configuration per shot, then render it."""
import argparse
import csv
import hashlib
import json
import math
from pathlib import Path
import subprocess


MODES = {
    "shutter": [],
    "shutter8": [],
    "tz": ["-TemporalZ"],
    "tzpt": ["-TemporalZ", "-RestirPT"],
    "tzpt0": ["-TemporalZ", "-RestirPT", "-PtNeighbors", "0"],
    "tzexpected": ["-TemporalZ", "-PtExpected"],
}


def select(rows, budget):
    if not math.isfinite(budget) or budget <= 0:
        raise ValueError("GPU budget must be finite and positive")
    choices = []
    for row in rows:
        case = row["case"]
        if case not in MODES:
            continue
        ms, spatial, temporal = (float(row[k]) for k in ("gpuMs","rmse","temporal"))
        if not all(math.isfinite(x) and x >= 0 for x in (ms,spatial,temporal)) or ms == 0:
            raise ValueError("Invalid measurements for "+case)
        # Normalize temporal squared error by two (difference of two frames).
        cost = spatial**2 + .5*temporal**2
        choices.append((ms, cost, case, int(row["spp"])))
    if not choices:
        raise ValueError("No shutter trials in profile")
    eligible = [r for r in choices if r[0] <= budget]
    if eligible:
        ms, cost, case, spp = min(eligible,key=lambda v:(v[1],v[0]))
    else:
        ms, cost, case, spp = min(choices)
    return dict(case=case, samples=spp, score=cost, gpuMs=ms, budgetMs=budget,
                overBudget=not eligible)


def plan(profile, scene, budget):
    with (profile/"comparison.csv").open(encoding="utf-8-sig") as f:
        rows = list(csv.DictReader(f))
    result = select(rows,budget)
    inputs = {}
    for row in rows:
        mode = row["case"]
        if mode not in MODES:
            continue
        path = profile/"runs"/mode/"run.json"
        meta = json.loads(path.read_text(encoding='utf-8-sig'))
        if not meta["cameraShutter"] or meta["samples"]!=int(row["spp"]):
            raise ValueError("Wrong shutter/spp in "+mode)
        for key in ("width","height","fps","scene","start","frames"):
            if inputs.setdefault(key,meta[key]) != meta[key]:
                raise ValueError("Mixed profiles: "+key)
        hashes = {item["file"]:item["sha256"].lower() for item in meta["inputs"]}
        for file in [scene, Path("shaders/examples/31_generic_path.hlsl"),Path("tools/gen_scene.ps1")]:
            if file.name in hashes and hashes[file.name]!=hashlib.sha256(file.read_bytes()).hexdigest():
                raise ValueError("Profile out of date: "+file.name)
        if scene.name not in hashes or scene.stem != meta['scene']:
            raise ValueError("Different scene")
    result.update(inputs)
    return result


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("profile",type=Path)
    p.add_argument("scene",type=Path)
    p.add_argument("--budget-ms",type=float,required=True)
    p.add_argument("--output",type=Path,help="Without an output, only print the selection")
    p.add_argument("--shell",default="pwsh")
    p.add_argument("--start",type=int)
    p.add_argument("--frames",type=int)
    p.add_argument("--seed",type=int,default=317)
    a = p.parse_args()
    choice = plan(a.profile,a.scene,a.budget_ms)
    print(json.dumps(choice,indent=2),flush=True)
    if a.output is None:
        return
    if a.output.exists():
        p.error("Choose a new output directory")
    flags = MODES[choice["case"]]
    command = [a.shell,"-NoProfile","-File","tools/render_sequence.ps1","-Scene",str(a.scene.resolve()),
               "-Width",str(choice["width"]),"-Height",str(choice["height"]),"-Fps",str(choice["fps"]),
               "-Frames",str(choice["frames"] if a.frames is None else a.frames),
               "-StartFrame",str(choice["start"] if a.start is None else a.start),
               "-Seed",str(a.seed),"-Samples",str(choice["samples"]),"-CameraShutter",
               "-Exr","-ExrNoPresent","-FramesOnly","-NoDenoise","-GpuTiming","-GpuWarmupMs","150",
               "-OutDir",str(a.output.resolve()),*flags]
    subprocess.run(command,check=True)
    (a.output/"selection.json").write_text(json.dumps(choice,indent=2))


if __name__ == "__main__":
    main()
