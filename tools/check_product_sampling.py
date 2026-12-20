"""Compare static-scene linear EXR trials against a higher-spp frame."""
import argparse
import json
from pathlib import Path

import numpy as np
from compare_sequences import read, sequence


def load(folder):
    meta=json.loads((folder/"run.json").read_text(encoding="utf-8-sig"))
    files=sequence(folder/"raw")
    return meta, [files[i] for i in sorted(files)]


def gpu_summary(folder, meta):
    rows=np.atleast_1d(np.genfromtxt(folder/"frame_gpu.csv",names=True,delimiter=","))
    frames=np.arange(meta["start"],meta["start"]+meta["frames"])
    if not np.array_equal(rows["frame"],frames):
        raise ValueError("GPU timestamps do not match capture frames")
    setup,main,total=(rows[k] for k in ("setup_ms","main_ms","total_ms"))
    if not (np.isfinite(total).all() and (setup>=0).all() and (main>0).all()
            and np.allclose(setup+main,total,rtol=2e-5)):
        raise ValueError("Invalid GPU timing data")
    return np.median(setup),np.median(main),np.median(total),np.percentile(total,95)


def compare(reference, trials):
    ref, frames=load(reference)
    target=read(frames[0]).astype(np.float64)
    print("reference",ref["scene"],ref["samples"],"spp mean",target.mean())
    batch=None
    for folder in trials:
        meta, paths=load(folder)
        for key in ("scene","width","height","bsdfMode","coatSampling","lightingMode","integrator"):
            if meta.get(key)!=ref.get(key):
                raise ValueError(f"Mismatch in {key}")
        settings=meta["seed"],meta["samples"],len(paths),meta["start"]
        if (batch and batch!=settings) or meta["samples"]>=ref["samples"]:
            raise ValueError("Use matched low-spp trials and a higher-spp reference")
        batch=settings
        if meta.get("gpuMedianMs") is not None:
            print(folder, "tile",meta.get("productTile",0),
                  "GPU ms setup/main/total medians and total p95",
                  np.round(gpu_summary(folder,meta),5))
        if meta.get("productCounts"):
            totals = np.zeros(3)
            cap = meta["productCandidates"]
            for path in paths:
                x = read(path)
                k, groups, history = x.transpose(2,0,1)
                if (np.any(x < 0) or np.any(x != np.floor(x)) or np.any(k < groups)
                        or np.any(k > cap*groups) or np.any(history > groups)):
                    raise ValueError("Invalid candidate diagnostics")
                totals += x.sum((0,1),dtype=np.float64)
            k, groups, history = totals
            if groups == 0:
                raise ValueError("No eligible lighting proposals")
            print(folder, "mean K", k/groups, "saved vs cap", 1-k/(cap*groups),
                  "history fraction", history/groups)
            continue
        mse, means, maes=[],[],[]
        mean=np.zeros_like(target)
        m2=np.zeros_like(target)
        for j,path in enumerate(paths,1):
            x=read(path).astype(np.float64)
            delta=x-mean
            mean+=delta/j
            m2+=delta*(x-mean)
            mse.append(np.mean((x-target)**2))
            means.append(x.mean())
            maes.append(np.mean(np.abs(x-target)))
        print(folder, "adaptive cap" if meta.get("adaptiveProduct") else "K",meta.get("productCandidates",1),"RMSE",np.sqrt(np.mean(mse)),
              "MAE",np.mean(maes),"temporal RMS",
              np.sqrt(m2.mean()/(len(paths)-1)) if len(paths)>1 else None,
              "mean",np.mean(means),"output ms/frame",
              meta.get("rawOutputIntervalMs"))


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference",type=Path)
    parser.add_argument("trials",type=Path,nargs="+")
    args=parser.parse_args()
    compare(args.reference,args.trials)
