"""Compare measured GPU directional flux with CPU dielectric walks."""
import argparse
import csv
import json
from pathlib import Path

import numpy as np
from compare_sequences import read, sequence
from sample_coat_walk import MU, ROUGH, COLOR, HOLDOUT


def gpu(path, holdout=False):
    meta = json.loads((path/"run.json").read_text(encoding="utf-8-sig"))
    if not meta.get("coatDirections") or meta["width"]%64 or meta["height"]!=80:
        raise ValueError(f"Expected -CoatDirections in {path}")
    if bool(meta.get("coatHoldout")) != holdout:
        raise ValueError("GPU and reference must use the same angle grid")
    name = "azimuth" if meta.get("coatAzimuth") else "scatter" if meta["coatScatter"] else meta["bsdfMode"]
    files = sequence(path/"raw")
    if len(files)!=1:
        raise ValueError("Expected one diagnostic frame")
    flux = read(next(iter(files.values()))).reshape(5,4,4,-1,64,3).mean(3,dtype=np.float64)
    if not np.isfinite(flux).all() or flux.min()<0:
        raise ValueError("Invalid angular flux")
    return name, flux[:3]


def report(folder, runs, grid=(ROUGH, MU)):
    roughs, angles = grid
    rows = []
    for model in ("smith","independent"):
        data = np.load(folder/(model+".npz"))
        for key, expected in [("rough", roughs), ("mu", angles), ("pigment", COLOR)]:
            np.testing.assert_allclose(data[key], expected)
        t = data["totals"]
        n = int(data["samples"])
        bins = data["bins"].reshape(4,4,64,4)
        rgb = t[:,:,6:9]
        se = np.sqrt(np.maximum(0, t[:,:,9:12]-rgb**2)/(n-1))
        np.testing.assert_allclose(bins.sum(2)[:,:,1:], rgb, atol=1e-9)
        np.testing.assert_allclose(bins.sum(2)[:,:,0], t[:,:,0])
        np.testing.assert_allclose(t[:,:,0]+t[:,:,12]+t[:,:,13], 1)
        if not np.isfinite(t).all():
            raise ValueError("Invalid reference")
        for name, a in runs:
            # Each bin is already integrated in projected solid angle.
            sums = a.sum(axis=3)
            diff = sums[2]-rgb
            tv = .5*np.abs(a[2]/sums[2,:,:,None,:]-bins[:,:,:,1:]/rgb[:,:,None,:]).sum(axis=2)
            if name!="roughplastic" and abs(sums[1]-1).max()>.005:
                raise ValueError("White furnace energy regression")
            print(model, name, "paint MAE %.6f max %.6f mean TV %.6f" %
                  (np.abs(diff).mean(),np.abs(diff).max(),tv.mean()))
            # Black backing isolates the surface. Marginalize exit cosine.
            def azimuth(flux):
                phi = flux.reshape(4,4,8,8).sum(axis=2)
                return phi/phi.sum(axis=-1,keepdims=True)
            phi_tv = .5*np.abs(azimuth(a[0,...,0])-azimuth(bins[...,0])).sum(-1)
            print("surface azimuth TV", phi_tv.mean(), "by roughness", phi_tv.mean(1))
            if name in ("walkcoat", "azimuth"):
                # A lossless white backing returns all transmitted flux.
                trans = sums[1,...,0]-sums[0,...,0]
                r_err = abs(sums[0,...,0]-t[...,0])
                t_err = abs(trans-(1-t[...,0]))
                print("surface R/T MAE", r_err.mean(), t_err.mean(),
                      "max", r_err.max(), t_err.max())
                if model=="smith" and (r_err.max()>.01 or t_err.max()>.01 or
                                       abs(diff).mean()>.002 or tv.mean()>.025):
                    raise ValueError("Walk LUT regression")
            for i, rough in enumerate(roughs):
                for j, mu in enumerate(angles):
                    r = t[i,j,0]
                    row = dict(model=model, shader=name, samples=n, roughness=rough, mu=mu,
                               phi_tv=phi_tv[i,j], R=r, T=1-r, R_se=np.sqrt(r*(1-r)/(n-1)),
                               R1=t[i,j,1], T1=t[i,j,2], mean_hits=t[i,j,3],
                               mean_substrate_hits=t[i,j,4], mean_first_order=t[i,j,5],
                               repeated_substrate=t[i,j,13], gpu_R=sums[0,i,j,0],
                               gpu_white=sums[1,i,j,0])
                    for c, channel in enumerate("rgb"):
                        row["walk_"+channel]=rgb[i,j,c]
                        row["se_"+channel]=se[i,j,c]
                        row["gpu_"+channel]=sums[2,i,j,c]
                        row["tv_"+channel]=tv[i,j,c]
                    rows.append(row)
    with (folder/"comparison.csv").open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f,fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder",type=Path)
    parser.add_argument("runs",type=Path,nargs="+")
    parser.add_argument("--holdout",action="store_true")
    args=parser.parse_args()
    from coat_report import write_report
    grid = HOLDOUT if args.holdout else (ROUGH, MU)
    runs = [gpu(p, args.holdout) for p in args.runs]
    report(args.folder, runs, grid)
    write_report(args.folder, runs, grid)
