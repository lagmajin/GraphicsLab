"""Measure how the one-cell gather kernel reshapes the photon deposit.

The AOV gathers the photon grid trilinearly (one cell) at four taps a fraction
of a cell apart. Averaged over the pixel jitter that is a 2x2-cell box filter,
so convolving the dumped deposit with it and re-binning by world radius shows
how much of the caustic profile change is the gather itself.

Run with the bundled venv:
  .\\tools\\mitsuba-venv\\Scripts\\python.exe .\\tools\\photon_gather_effect.py scenes\\caustic_patch.json captures\\photons_patch.bin
"""
import json
import sys

import numpy as np

FINE = (256, 96, 256)
HALF = np.array([0.60, 0.30, 0.60])
EDGES = np.array([0.0, 0.01, 0.02, 0.03, 0.04, 0.05, 0.06, 0.08, 0.10])


def main(scene_path, dump_path):
    scene = json.load(open(scene_path, encoding="utf-8-sig"))
    ball = next(o for o in scene["objects"] if o["type"] == "sphere")
    center = np.array(ball["center"], float)
    cam = scene["camera"]
    pos = np.array(cam["position"], float)
    target = np.array(cam["target"], float)
    fwd = target - pos
    fwd /= np.linalg.norm(fwd)
    grid_center = pos + fwd * max(cam["focusDistance"], 0.3)

    raw = np.fromfile(dump_path, dtype=np.uint32)
    cells = raw.reshape(-1, 4)[: FINE[0] * FINE[1] * FINE[2]].astype(np.float64)
    dep = cells[:, :3].sum(axis=1).reshape(FINE, order="C").sum(axis=1)  # (x, z)

    # 2x2 box = the expected trilinear gather under uniform pixel jitter.
    gathered = np.zeros_like(dep)
    for dx in (0, 1):
        for dz in (0, 1):
            gathered += np.roll(np.roll(dep, dx, axis=0), dz, axis=1)
    gathered *= 0.25

    xs = grid_center[0] - HALF[0] + (np.arange(FINE[0]) + 0.5) / FINE[0] * 2 * HALF[0]
    zs = grid_center[2] - HALF[2] + (np.arange(FINE[2]) + 0.5) / FINE[2] * 2 * HALF[2]
    r = np.hypot(xs[:, None] - center[0], zs[None, :] - center[2])
    area = np.pi * (EDGES[1:] ** 2 - EDGES[:-1] ** 2)
    prof = []
    for a in (dep, gathered):
        h, _ = np.histogram(r.ravel(), bins=EDGES, weights=a.ravel())
        prof.append(h / area)
    raw_p, gat_p = prof
    raw_p /= raw_p[2]
    gat_p /= gat_p[2]
    print("bin(cm)   deposit   gathered   gathered/deposit")
    for i, (lo, hi) in enumerate(zip(EDGES[:-1], EDGES[1:])):
        print(f"{lo*100:3.0f}-{hi*100:3.0f}   {raw_p[i]:8.3f}  {gat_p[i]:9.3f}  {gat_p[i]/max(raw_p[i],1e-9):9.3f}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
