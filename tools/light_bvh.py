"""Append static light trees after the existing SLM1 geometry and light tables."""
import json
from pathlib import Path
import struct
import sys

import numpy as np


def build(scene, binary):
    lights = json.loads(Path(scene).read_text(encoding="utf-8-sig"))["lights"]
    records = []
    roots = {}

    def tree(lo, hi, powers, ids):
        centers = (lo + hi) * .5

        def split(indices):
            node = base + len(records)
            records.append(None)
            lower = lo[indices].min(axis=0)
            upper = hi[indices].max(axis=0)
            power = powers[indices].sum()
            left = right = light = 0
            if len(indices) > 1:
                axis = np.ptp(centers[indices], axis=0).argmax()
                half = len(indices) // 2
                order = indices[np.argpartition(centers[indices, axis], half)]
                left, right = split(order[:half]), split(order[half:])
            else:
                light = ids[indices[0]]
            records[node-base] = struct.pack("<8f4I", *lower, power, *upper, 0,
                                             left, right, light, len(indices))
            return node

        return split(np.arange(len(ids)))

    with Path(binary).open("r+b") as f:
        magic, version, count, base = struct.unpack("<4sIII", f.read(16))
        if (magic, version) != (b"SLM1", 1) or f.seek(0, 2) != 16 + 160*count + 48*base:
            raise ValueError("invalid SLM1 layout")
        points = [i for i, light in enumerate(lights) if light["type"].lower() == "point"]
        if points:
            xyz = np.array([lights[i]["position"] for i in points], dtype=float)
            flux = np.array([np.dot(lights[i]["color"], [.2126, .7152, .0722]) *
                             lights[i]["intensity"] for i in points])
            roots["POINT"] = tree(xyz, xyz, np.maximum(flux, 0), points)
        if count:
            tris = np.memmap(binary, mode="r", dtype="<f4", offset=16, shape=(count, 40))
            ids = np.flatnonzero(tris[:, 38] > 0)
            if ids.size:
                p = tris[ids, :12].reshape(-1, 3, 4)[:, :, :3].astype(float)
                area = .5 * np.linalg.norm(np.cross(p[:, 1]-p[:, 0], p[:, 2]-p[:, 0]), axis=1)
                roots["MESH"] = tree(p.min(1), p.max(1), area * tris[ids, 38], ids)
            del tris
        if not records:
            raise ValueError("Light BVH needs point lights or emissive triangles")
        if len(records) >= 1 << 23:
            raise ValueError("Light BVH exceeds reservoir leaf storage")
        f.seek(0, 2)
        f.writelines(records)
        f.seek(12)
        f.write(struct.pack("<I", base + len(records)))
    return {"BASE": base, **roots}


if __name__ == "__main__":
    for name, value in build(*sys.argv[1:]).items():
        print(f"#define LIGHT_BVH_{name} {value}u")
