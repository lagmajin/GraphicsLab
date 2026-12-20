"""Batch reference measurements, including angular flux, not a fitted model."""
import argparse
from pathlib import Path
import numpy as np
from coat_walk import walk

ROUGH = (.25, .5, .65, 1.)
MU = (.1, .35, .7, 1.)
HOLDOUT = ((.28,.47,.72,.91), (.075,.23,.56,.92))
COLOR = np.array([.65, .35, .1])


def measure(rough, mu, count, seed, independent):
    rng = np.random.default_rng(seed)
    totals = np.zeros(14)
    histogram = np.zeros((8, 8, 4))
    for start in range(0, count, 16384):
        p = walk(rough, mu, min(count-start, 16384), rng, independent=independent)
        weight = COLOR ** p.base_hits[:, None]
        r = p.first_z > 0
        first = p.first_order == 1
        totals += np.array([r.sum(), (r & first).sum(), (~r & first).sum(),
                            p.collisions.sum(), p.base_hits.sum(), p.first_order.sum(),
                            *weight.sum(0), *(weight**2).sum(0),
                            (p.base_hits == 1).sum(), (p.base_hits >= 2).sum()])
        phi = np.arctan2(p.direction[:,1], p.direction[:,0])
        k = np.minimum(7, (8*p.direction[:,2]).astype(int))*8
        k += np.minimum(7, (8*np.abs(phi)/np.pi).astype(int))
        for j, w in enumerate((r, *weight.T)):
            histogram[:,:,j] += np.bincount(k, weights=w, minlength=64).reshape(8,8)
    return totals/count, histogram/count


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--samples", type=int, default=131072)
    parser.add_argument("--seed", type=int, default=123)
    parser.add_argument("--holdout",action="store_true")
    args = parser.parse_args()
    rough, angles = HOLDOUT if args.holdout else (ROUGH, MU)
    if args.samples < 1:
        parser.error("Need positive samples")
    args.output.mkdir(exist_ok=True, parents=True)
    for independent in (False, True):
        model = "independent" if independent else "smith"
        totals = np.empty((4,4,14))
        bins = np.empty((4,4,8,8,4))
        for i,r in enumerate(rough):
            for j,mu in enumerate(angles):
                totals[i,j], bins[i,j] = measure(r,mu,args.samples,[args.seed,i,j,int(independent)],independent)
            print(model, r, "R", totals[i,:,0], "paint", totals[i,3,6:9], flush=True)
        np.savez(args.output/(model+".npz"), totals=totals, bins=bins,
                 samples=args.samples, seed=args.seed, rough=rough, mu=angles, pigment=COLOR)


if __name__ == "__main__":
    main()
