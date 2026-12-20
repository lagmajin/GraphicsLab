"""Compare raw white furnace batches against deterministic azimuth quadrature."""
import argparse
import json
from pathlib import Path

import numpy as np
from check_coat_walk import gpu
from compare_sequences import read, sequence


def compare(reference, runs):
    name, flux = gpu(reference)
    if name != "azimuth":
        raise ValueError("Use -CoatDirections -CoatAzimuth as reference")
    target = flux.sum(3)
    batch = None
    for path in runs:
        meta = json.loads((path/"run.json").read_text(encoding="utf-8-sig"))
        files = sequence(path/"raw")
        if (not meta["whiteFurnace"] or meta.get("coatDirections") or
                not meta.get("coatAzimuth") or meta["height"] != 80 or len(files) != 1):
            raise ValueError(f"Expected stochastic azimuth furnace in {path}")
        current = meta["samples"], meta["width"]
        if batch is not None and batch != current:
            raise ValueError("Compare equal sample counts and batch sizes")
        batch = current
        x = read(next(iter(files.values())))[:48].reshape(3,4,4,current[1],3)
        error = x-target[:,:,:,None,:]
        bias = np.abs(error.mean(3))
        rmse = np.sqrt(np.mean(error**2,axis=(1,2,3,4)))
        print(path, "RMSE", np.sqrt(np.mean(error**2)), "black/white/paint", rmse,
              "max absolute mean error", bias.max())
        if np.any(bias > .001 + 6*error.std(3)/np.sqrt(current[1])):
            raise ValueError("Mean outside six standard errors plus quadrature tolerance")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("runs", type=Path, nargs="+")
    args = parser.parse_args()
    compare(args.reference, args.runs)
