"""Static-camera EXR study. Report raw linear RGB and temporal error without denoising."""
import argparse
import csv
import json
import os
from pathlib import Path
import subprocess

os.environ["OPENCV_IO_ENABLE_OPENEXR"] = "1"
import cv2
import numpy as np


def frames(folder):
    for path in sorted((folder/"raw").glob("frame_*.exr")):
        x = cv2.imread(str(path), -1)
        if x is None or x.ndim != 3 or x.shape[2] != 3 or not np.isfinite(x).all():
            raise ValueError(path)
        yield x.astype(np.float64)


def rms(x):
    return float(np.sqrt(np.mean(x*x)))


def report(folder, ref):
    x = np.stack(list(frames(folder)))
    info = json.loads((folder/"run.json").read_text(encoding="utf-8-sig"))
    with (folder/"frame_gpu.csv").open() as f:
        t = [float(row["total_ms"]) for row in csv.DictReader(f)]
    if len(t) != len(x) or len(t) != info["frames"] or x.shape[1:] != ref.shape:
        raise ValueError(folder)
    delta = x-ref
    return dict(case=folder.name, spp=info["samples"], frames=len(x),
                rmse=rms(delta), chroma=rms(delta-delta.mean(axis=-1, keepdims=True)),
                temporal=rms(np.diff(x, axis=0)), averageError=rms(delta.mean(axis=0)),
                mean=float(x.mean()), peak=float(x.max()), gpuMs=float(np.median(t[1:])))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("output", type=Path)
    p.add_argument("--shell", default="pwsh")
    p.add_argument("--scene", default="environment_lights")
    p.add_argument("--frames", type=int, default=8)
    p.add_argument("--width", type=int, default=160)
    p.add_argument("--height", type=int, default=90)
    p.add_argument("--spp", type=int, nargs="+", default=[1,2,4,8,16])
    p.add_argument("--cases", nargs="+", default=["base","TemporalZ","RestirPT","PtMutation","TemporalZ+PtMutation"])
    p.add_argument("--reference", default="base")
    p.add_argument("--cache",type=Path)
    p.add_argument("--reference-spp",type=int,default=128)
    a = p.parse_args()
    if a.frames < 2:
        p.error("need at least 2 frames")
    a.output.mkdir(parents=True, exist_ok=False)

    def render(case, samples, reference=False):
        allowed = {"TemporalZ","RestirPT","PtMutation","PtExpected","SunManifold",
                   "SpectralBands","Glints","NeuralCache","CausticPartition"}
        if case != "base" and not set(case.split("+")) <= allowed:
            raise ValueError("Unknown study case: "+case)
        folder = a.output/("reference" if reference else f"{case}-{samples}")
        flags = [] if case == "base" else ["-"+s for s in case.split("+")]
        if "-NeuralCache" in flags:
            if not a.cache:
                p.error("NeuralCache requires --cache")
            flags.insert(flags.index("-NeuralCache")+1,str(a.cache))
        command = [a.shell,"-NoProfile","-File","tools/render_sequence.ps1","-Scene",a.scene,
                   "-Width",str(a.width),"-Height",str(a.height),"-Frames",str(a.frames),
                   "-Samples",str(samples),"-Seed","631" if reference else "317",
                   "-Exr","-GpuTiming","-NoDenoise","-FramesOnly","-OutDir",str(folder),*flags]
        subprocess.run(command,check=True)
        return folder

    reference = list(frames(render(a.reference,a.reference_spp,True)))
    if len(reference) != a.frames:
        raise ValueError("incomplete reference")
    ref = np.mean(reference,axis=0)
    with (a.output/"quality.csv").open("w",newline="") as f:
        writer = None
        for n in a.spp:
            for case in a.cases:
                row = report(render(case,n),ref)
                if writer is None:
                    writer = csv.DictWriter(f,fieldnames=list(row))
                    writer.writeheader()
                writer.writerow(row)
                f.flush()


if __name__ == "__main__":
    main()
