"""Audit 10 Hz local projected MAC probes. Speeds in m/s, curl in 1/s."""
from pathlib import Path
import argparse
import numpy as np

DX = .085


def metrics(folder):
    v = np.memmap(folder/"vel.bin", "<i2", "r").reshape(-1,42,122,162,3)
    sea = np.memmap(folder/"sea.bin", "<f4", "r").reshape(-1,2,240,320,12)
    if len(v) != (len(sea)+2)//3:
        raise ValueError("probe length")
    # Keep the actual shelf and nearby water, ignoring the edge of the local grid.
    bed = sea[0,0,69:171,89:231,0]
    height = (np.arange(1,39)[:,None,None]+.5-14)*DX
    band = (height > bed) & (height < bed+.85) & (bed > -.7)
    rows = []
    for frame in v:
        f = frame[1:39,10:112,10:152]
        wet = f[...,0] != -32768
        if np.any(np.abs(f[wet].astype(np.int32))==32767):
            raise ValueError("saturated velocity probe")
        x,y,z = np.moveaxis(f.astype(np.float32)*.001,-1,0)
        # All six adjacent cells must be wet. Ignore array wraparound explicitly.
        interior = wet.copy()
        for axis in range(3):
            interior &= np.roll(wet,1,axis)&np.roll(wet,-1,axis)
            interior.swapaxes(0,axis)[[0,-1]]=False
        u,vv,w = [(a+np.roll(a,-1,k))*.5 for a,k in zip((x,y,z),(2,1,0))]
        valid = interior & band
        for axis in range(3):
            valid &= np.roll(interior,1,axis)&np.roll(interior,-1,axis)
        def deriv(a,k):
            return (np.roll(a,-1,k)[valid]-np.roll(a,1,k)[valid])/(2*DX)
        wx = deriv(w,1)-deriv(vv,0)
        wy = deriv(u,0)-deriv(w,2)
        wz = deriv(vv,2)-deriv(u,1)
        # Opposing horizontal currents two cells apart in one connected column.
        horizontal = np.hypot(u,vv)
        active = interior & band & (horizontal>.15)
        pair = active[2:] & active[:-2] & interior[1:-1]
        dot = u[2:]*u[:-2]+vv[2:]*vv[:-2]
        reverse = dot < -.5*horizontal[2:]*horizontal[:-2]
        if not valid.any() or not pair.any():
            raise ValueError("empty wet region")
        rms = lambda x: float(np.sqrt(np.mean(x*x)))
        # A two-cell derivative is blind to one-cell sign flips. Check for
        # high-frequency shear and compare it with a four-cell baseline.
        rms_steps = []
        for step in (1, 2):
            vals = []
            for k in range(3):
                sel = valid & np.roll(valid,1,k) & np.roll(valid,2,k)
                sel.swapaxes(0,k)[:2] = False
                for vel in (u,vv,w):
                    vals.append((np.roll(vel,step,k)[sel]-vel[sel])**2)
            rms_steps.append(np.sqrt(np.concatenate(vals).mean()))
        rows.append([np.sqrt(np.mean(wx*wx+wy*wy)), rms(wz), rms(w[valid]),
                     rms(np.hypot(horizontal[valid],w[valid])), 100*reverse[pair].mean(),
                     valid.sum(),pair.sum(),np.percentile(np.hypot(horizontal[valid],w[valid]),99),
                     rms_steps[0]/max(rms_steps[1],1.e-8)])
    return np.array(rows)


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("folders", type=Path, nargs="+")
    args = ap.parse_args()
    print("mean per snapshot: horizontal-axis curl RMS, vertical-axis curl RMS, W RMS, speed RMS, reversed %, curl samples, pairs, P99 speed, one/two cell shear ratio")
    for folder in args.folders:
        data = metrics(folder)
        print(folder, "all", data.mean(axis=0).round(5))
        if len(data)>28:
            print(folder, "from F84", data[28:].mean(axis=0).round(5))
