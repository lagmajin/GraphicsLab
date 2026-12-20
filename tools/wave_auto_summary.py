"""Export wave auto-selection benchmark reports without copying bulky EXR sequences."""
import argparse
import csv
import json
from pathlib import Path
import re
import shutil


def manifest(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def summarize(folder):
    """Compare queue scheduling only against the same proposal strategy."""
    with (folder/"comparison.csv").open(encoding="utf-8-sig") as handle:
        rows={row["folder"]:row for row in csv.DictReader(handle)}
    for name in ("auto", "auto-share"):
        if name not in rows:
            continue
        peer = "share" if name=="auto-share" else "inline"
        if peer not in rows:
            raise ValueError(f"{folder}: missing {peer} control")
        baseline,trial=rows[peer],rows[name]
        if (baseline["mode"]!="inline" or trial["shared"]!=baseline["shared"]
                or trial["shared"] != str(name=="auto-share")):
            raise ValueError("Expected matched inline proposal streams")
        is_shared=name=="auto-share"
        profile=manifest(folder/name/"wave_selection.json")
        plan=profile["plan"]
        meta=manifest(folder/name/"run.json")
        if not meta["waveAuto"] or meta["waveScratchBytes"]!=plan["scratch"] or plan["scratch"]>profile["budget"]:
            raise ValueError("Invalid memory accounting")
        if (trial["mode"]!=plan["mode"] or trial["fifo"]!=str(plan["fifo"])
                or int(trial["batch_rows"])!=plan["rows"]
                or int(trial["scratch_bytes"])!=plan["scratch"]):
            raise ValueError("Selection does not match the measured queue")
        base_ms=float(baseline["gpu_ms"])
        gpu_ms=float(trial["gpu_ms"])
        base_wall=float(baseline["wall_ms"])
        wall=float(trial["wall_ms"])
        block=float(baseline["block4_log_rms"])
        yield dict(scene=meta["scene"], width=meta["width"], height=meta["height"],
                   samples=meta["samples"], frames=meta["frames"], seed=meta["seed"],
                   replay=meta["gpuReplay"], dxr=meta["dxr"], shared=is_shared,
                   queue="fifo" if plan["fifo"] else plan["mode"], band_rows=plan["rows"],
                   capacity=plan["capacity"], scratch_mib=plan["scratch"]/1048576,
                   budget_mib=profile["budget"]/1048576,
                   reason=profile["reason"], cache=profile["cacheHit"],
                   program_cache=profile["programHit"], selection_ms=meta["waveSelectionMs"],
                   baseline_ms=base_ms, gpu_ms=gpu_ms, p95_ms=float(trial["p95_ms"]),
                   saved_pct=100*(1-gpu_ms/base_ms), base_wall_ms=base_wall,
                   wall_ms=wall, wall_saved_ms=base_wall-wall,
                   block_delta_pct=100*(float(trial["block4_log_rms"])/block-1) if block else None,
                   mae=float(trial["share_mae" if is_shared else "paired_mae"]),
                   peak=float(trial["share_peak" if is_shared else "paired_max"]))


def export(directory, sources):
    sources=list(sources)
    if len({source.name.casefold() for source in sources})!=len(sources):
        raise ValueError("Study names must be unique")
    directory.mkdir(exist_ok=True,parents=True)
    measurements=[]
    for source in sources:
        if not re.fullmatch(r"[a-zA-Z0-9_-]+",source.name):
            raise ValueError("Choose simple study folder names")
        dest=directory/source.name
        if dest.resolve()==source.resolve():
            raise ValueError("Export into a separate directory")
        dest.mkdir(exist_ok=True)
        for filename in ("trials.json","comparison.html"):
            shutil.copy2(source/filename,dest/filename)
        for i,t in enumerate(manifest(source/"trials.json")):
            sub=Path(t["scene"])/("round-"+str(t["round"]))
            folder=source/sub
            if not folder.resolve().is_relative_to(source.resolve()):
                raise ValueError("Invalid scene name")
            for r in summarize(folder):
                measurements.append(dict(group=source.name,trial=i,**r))
            out=dest/sub
            out.mkdir(exist_ok=True,parents=True)
            shutil.copy2(folder/"comparison.csv",out)
            for entry in t["order"]:
                if not re.fullmatch(r"[a-z-]+",entry):
                    raise ValueError("Invalid variant")
                target=out/entry
                target.mkdir(exist_ok=True)
                meta=manifest(folder/entry/"run.json")
                files=["run.json","wall_ms.txt","frame_gpu.csv"]
                if meta.get("gpuReplay"):
                    files.append("frame_capture_gpu.csv")
                if meta.get("waveAuto"):
                    files.append("wave_selection.json")
                for filename in files:
                    shutil.copy2(folder/entry/filename,target/filename)
            ref=folder.parent/"reference"/"run.json"
            if ref.exists():
                (out.parent/"reference").mkdir(exist_ok=True)
                shutil.copy2(ref,out.parent/"reference"/"run.json")
    if not measurements:
        raise ValueError("No auto benchmarks")
    with (directory/"summary.csv").open("w",encoding="utf-8-sig",newline="") as handle:
        writer=csv.DictWriter(handle,fieldnames=list(measurements[0]))
        writer.writeheader()
        writer.writerows(measurements)
    template=Path(__file__).with_suffix(".html").read_text(encoding="utf-8-sig")
    data=json.dumps(measurements,allow_nan=False).replace("<",r"\u003c")
    (directory/"index.html").write_text(template.replace("__ROWS__",data),encoding="utf-8")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output",type=Path)
    parser.add_argument("studies",type=Path,nargs="+")
    args=parser.parse_args()
    export(args.output,args.studies)
