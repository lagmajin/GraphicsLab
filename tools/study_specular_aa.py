"""Linear, paired-seed regression study for normal mip filtering and wave AA."""
import argparse
import json
from pathlib import Path
import subprocess
import os
os.environ["OPENCV_IO_ENABLE_OPENEXR"] = "1"
import cv2
import numpy as np
from study_normal_derivatives import panel


def make_scene(folder, near=False):
    s = json.loads(Path("scenes/textured_lights.json").read_text(encoding="utf8"))
    s["camera"].update(position=[0,3,0],target=[0,0,0],up=[0,0,1],
                       focalLengthMm=30,shutterAngle=0,fNumber=64)
    # Looking down with +Z up makes screen right +X.
    panel(folder,"foil",-5,0,.5)
    s["objects"] = [
        dict(name="foil",type="mesh",asset="foil.gltf",material="metal"),
        dict(name="water",type="ocean",center=[0,0,0],material="water",rimLight=False,
             waveScale=.7 if near else .032,choppiness=.55,waveWarp=.25)]
    s["materials"] = {
        "metal":dict(s["materials"]["matte"],metal=1,rough=.14,albedo=[.85]*3,
                     textureMaps="normal",textureScale=1 if near else 24),
        "water":dict(s["materials"]["matte"],rough=.025,ior=1.333,transmission=1)}
    s["whitecaps"] = False  # separate slope-dependent foam coverage from sun-glitter AA
    s["lights"] = [dict(type="sun",direction=[0,1,.1],color=[1,.9,.8],intensity=2,
                        angularRadius=.005)]
    s["environment"].update(sunIntensity=0,sunDirection=[0,1,.1])
    s["textureAtlas"] = ["flat.png","normal.png","flat.png"]
    rng = np.random.default_rng(105)
    slopes = rng.normal(size=(256,256,2))
    slopes = cv2.GaussianBlur(slopes,(7,7),1.15)
    slopes *= .07 / slopes.std()
    n = np.dstack([slopes,np.ones((256,256))])
    n /= np.linalg.norm(n,axis=-1,keepdims=True)
    for name,data in [("normal.png",np.round(127.5*(1+n)).astype(np.uint8)),
                      ("flat.png",np.full(n.shape,128,np.uint8))]:
        if not cv2.imwrite(str(folder/name),data[:,:,::-1]):
            raise RuntimeError(name)
    return s


def load(folder):
    frames = np.stack([cv2.imread(str(p),-1) for p in sorted((folder/"raw").glob("*.exr"))])
    if not np.isfinite(frames).all():
        raise ValueError("Nonfinite radiance")
    return frames.astype(np.float64)


def compare(folder, names, reference):
    ref = load(reference)
    result = {}
    for mode in names:
        frames = load(folder/mode)
        if frames.shape != ref.shape:
            raise ValueError("Frame count or resolution mismatch")
        info = json.loads((folder/mode/"run.json").read_text(encoding="utf-8-sig"))
        metrics = dict(process_ms=info["renderProcessMs"],backend=info["backend"])
        for label,x in [("metal",15),("water",135)]:
            a = frames[:,18:118,x:x+90]
            target = ref[:,18:118,x:x+90]
            error = a-target
            metrics[label] = dict(mean=a.mean(),ref_mean=target.mean(),mae=np.abs(error).mean(),
                delta_mae=np.abs(np.diff(error,axis=0)).mean(),
                log_mae=np.abs(np.log1p(np.maximum(a,0))-np.log1p(np.maximum(target,0))).mean(),
                p99=np.percentile(a,99),max=a.max())
        result[mode] = metrics
    return result


def render(source, dest, frames, samples, seed, vulkan):
    cmd = ["pwsh","-NoProfile","-File","tools/render_sequence.ps1",
           "-Scene",str(source),"-Frames",str(frames),"-Samples",str(samples),
           "-Seed",str(seed),"-Width","240","-Height","136",
           "-Exr","-NoDenoise","-FramesOnly","-OutDir",str(dest)]
    subprocess.run(cmd + (["-Vulkan"] if vulkan else []),check=True)


def reference_sequence(folder, seeds, frames, vulkan):
    """Average independent seeds per frame, never mixing shutter times."""
    dest = folder/"reference"
    if len(seeds)==1:
        render(folder/"off.json",dest,frames,128,seeds[0],vulkan)
        return
    parts = []
    for seed in seeds:
        part = folder/f"reference-{seed}"
        render(folder/"off.json",part,frames,128,seed,vulkan)
        parts.append(part)
    merge_reference(parts,dest,frames,seeds)


def merge_reference(parts,dest,frames,seeds):
    raw = dest/"raw"
    raw.mkdir(parents=True)
    for index in range(frames):
        filename = f"frame_{index:06d}.exr"
        total = np.zeros((136,240,3),np.float64)
        for part in parts:
            pixels = cv2.imread(str(part/"raw"/filename),-1)
            if pixels is None or pixels.shape!=total.shape or not np.isfinite(pixels).all():
                raise ValueError(f"Invalid reference in {part}/{filename}")
            total += pixels
        if not cv2.imwrite(str(raw/filename),(total/len(parts)).astype(np.float32)):
            raise RuntimeError("Could not write averaged EXR")
    (dest/"reference.json").write_text(json.dumps(dict(seeds=seeds,samples=128*len(seeds),
        frames=frames,inputs=[p.name for p in parts]),indent=2))


def summarize(runs):
    """Summarize independent seeds, keeping temporal differences within runs."""
    out = {}
    for mode in ("off","on"):
        group = [run[mode] for run in runs]
        out[mode] = {"median_process_ms": float(np.median([m["process_ms"] for m in group]))}
        for target in ("metal","water"):
            out[mode][target] = {
                k: float(np.mean([m[target][k] for m in group])) for k in group[0][target]}
    for target in ("metal","water"):
        x,y = out["off"][target],out["on"][target]
        y["mean_bias_percent"] = 100*(y["mean"]/max(y["ref_mean"],1e-12)-1)
        for key in ("mae","delta_mae","log_mae"):
            y[key+"_reduction_percent"] = 100*(1-y[key]/max(x[key],1e-12))
    return out


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("out",type=Path)
    parser.add_argument("--vulkan",action="store_true")
    parser.add_argument("--near",action="store_true")
    parser.add_argument("--frames",type=int,default=4)
    parser.add_argument("--samples",type=int,default=4)
    parser.add_argument("--seeds",type=int,nargs="+",default=[17])
    parser.add_argument("--reference-seeds",type=int,nargs="+",default=[91])
    parser.add_argument("--check",action="store_true",
                        help="Check the canonical four-sample fixture after recording all metrics")
    args = parser.parse_args()
    if args.frames<2 or not 1<=args.samples<128:
        parser.error("Need at least two frames and 1-127 samples")
    seeds = args.seeds+args.reference_seeds
    if len(set(seeds))!=len(seeds) or any(not 0<=s<=0xffffffff for s in seeds):
        parser.error("All render and reference seeds must be distinct uint32 values")
    if args.check and (args.samples!=4 or args.frames<4):
        parser.error("The regression thresholds are for 4 spp and at least four frames")
    folder = args.out.resolve()
    folder.mkdir(parents=True)
    scene = make_scene(folder,args.near)
    for mode in ("off","on"):
        scene["specularAA"] = mode=="on"
        (folder/(mode+".json")).write_text(json.dumps(scene))
    reference_sequence(folder,args.reference_seeds,args.frames,args.vulkan)
    runs = []
    for i,seed in enumerate(args.seeds):
        # Alternate launch order to reduce warm-up sensitivity.
        dest = folder/str(seed)
        dest.mkdir()
        for mode in (("off","on") if i%2==0 else ("on","off")):
            render(folder/(mode+".json"),dest/mode,args.frames,args.samples,seed,args.vulkan)
        record = compare(dest,["off","on"],folder/"reference")
        record["seed"] = seed
        runs.append(record)
        (dest/"metrics.json").write_text(json.dumps(record,indent=2))
    summary = summarize(runs)
    (folder/"metrics.json").write_text(json.dumps(dict(summary=summary,runs=runs,reference_seeds=args.reference_seeds),indent=2))
    print(json.dumps(summary,indent=2))
    if args.check:
        for target in ("metal","water"):
            x,y = summary["off"][target],summary["on"][target]
            if x["ref_mean"]<=0 or abs(y["mean_bias_percent"])>6:
                raise RuntimeError(f"{target}: unexpected average radiance")
            if args.near:
                if y["mae"]>1.01*x["mae"] or y["delta_mae"]>1.01*x["delta_mae"]:
                    raise RuntimeError(f"{target}: near-field regression")
            elif y["mae_reduction_percent"]<10 or y["delta_mae_reduction_percent"]<15:
                raise RuntimeError(f"{target}: insufficient reduction on subpixel detail")


if __name__ == "__main__":
    main()
