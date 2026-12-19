"""Bin a raw photon-grid dump by world radius and compare it with the analytic
ray bundle of the same scene.

The dump (--dumpphotons) is a uint4-per-cell array: the fine grid first
(PHOTON_GRID_X*Y*Z, index (x*Y + y)*Z + z), then the underwater grid. Deposits
land on the floor, so summing every cell by its XZ radius is enough.

Run with the bundled venv:
  .\\tools\\mitsuba-venv\\Scripts\\python.exe .\\tools\\photon_profile.py scenes\\caustic_ref.json captures\\photons.bin
"""
import json
import os
import sys

import numpy as np

from caustic_profile import EDGES, analytic_profile

FINE = (256, 96, 256)
HALF = np.array([0.60, 0.30, 0.60])


def main(scene_path, *dump_paths):
    scene = json.load(open(scene_path, encoding="utf-8-sig"))
    ball = next(o for o in scene["objects"] if o["type"] == "sphere")
    center = np.array(ball["center"], float)
    radius = float(ball["radius"])
    ior = float(scene["materials"][ball["material"]].get("ior", 1.5))

    cam = scene["camera"]
    pos = np.array(cam["position"], float)
    target = np.array(cam["target"], float)
    fwd = target - pos
    fwd /= np.linalg.norm(fwd)
    grid_center = pos + fwd * max(cam["focusDistance"], 0.3)

    xs = grid_center[0] - HALF[0] + (np.arange(FINE[0]) + 0.5) / FINE[0] * 2 * HALF[0]
    zs = grid_center[2] - HALF[2] + (np.arange(FINE[2]) + 0.5) / FINE[2] * 2 * HALF[2]
    r = np.hypot(xs[:, None] - center[0], zs[None, :] - center[2])

    cols = []
    for dump_path in dump_paths:
        raw = np.fromfile(dump_path, dtype=np.uint32)
        cells = raw.reshape(-1, 4)[: FINE[0] * FINE[1] * FINE[2]].astype(np.float64)
        power = cells[:, :3].sum(axis=1).reshape(FINE, order="C")  # index (x, y, z)
        proj = power.sum(axis=1)  # x,z
        counts, _ = np.histogram(r.ravel(), bins=EDGES, weights=proj.ravel())
        # Per-area value so it is directly comparable with the AOV profile.
        area = np.pi * (EDGES[1:] ** 2 - EDGES[:-1] ** 2)
        dens = counts / area
        cols.append(dens / dens[2])

    an = analytic_profile(center, radius, ior, 0.0)
    an = an / an[2]
    names = [os.path.basename(p) for p in dump_paths]
    print("bin(cm)  " + "  ".join(f"{n:>16s}" for n in names) + "          analytic")
    for i, (lo, hi) in enumerate(zip(EDGES[:-1], EDGES[1:])):
        print(f"{lo*100:3.0f}-{hi*100:3.0f}   " + "  ".join(f"{c[i]:16.3f}" for c in cols) + f"  {an[i]:16.3f}")


if __name__ == "__main__":
    main(sys.argv[1], *sys.argv[2:])
