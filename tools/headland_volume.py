"""Check 3-D shelf diagnostics for HEADLAND_3D=5 with HEADLAND_VELOCITY enabled."""
from pathlib import Path
import argparse
import re
import numpy as np


def audit(folder):
    book = np.loadtxt(folder / "volume.bin.ledger", ndmin=2)
    if not np.array_equal(book[:, 1], book[:, 2:6].sum(axis=1)):
        raise ValueError("unbalanced parcel transfer")
    logs = (folder / "sim.txt").read_text(encoding="utf-8")
    probes = np.array(re.findall(r"under roof (\d+) embedded (\d+)", logs), dtype=int)
    if len(probes) != (len(book)+2)//3 or probes[:, 1].any():
        raise ValueError("incomplete probe or solid penetration")
    if not probes[:, 0].max():
        raise ValueError("no particles beneath the roof")
    if (folder / "volume.bin.weights").exists():
        rows = np.array(re.findall(r"adapt split (\d+) merge (\d+) half (\d+) units (\d+) residual (\S+)", logs), dtype=float)
        if len(rows) != len(book)-1 or len(rows) == 0:
            raise ValueError("missing adaptive frames")
        if not np.all(rows[:, 2] == 2*np.cumsum(rows[:, 0]-rows[:, 1])):
            raise ValueError("unbalanced split/merge")
        if np.ptp(rows[:, 3]) or not np.all(rows[:, 4] <= 2e-6):
            raise ValueError("mass or momentum error")
        weights = np.fromfile(folder / "volume.bin.weights", "u1")
        if len(weights) != book[:, 5].sum() or not np.isin(weights, [1, 2]).all():
            raise ValueError("invalid flying parcel weights")
        surface = folder / "volume.bin.surface"
        if surface.exists() and surface.stat().st_size != len(book)*324*244*84:
            raise ValueError("invalid fine density cache")
        print("splits, merges, max momentum residual", rows[:, 0].sum(), rows[:, 1].sum(), rows[:, 4].max())
    air = np.memmap(folder/"volume.bin.bubbles", "u1", "r").reshape(len(book), 42, 122, 162)
    layers = np.count_nonzero(air, axis=1)
    if layers.max() < 2:
        raise ValueError("no bubble columns with multiple layers")
    print("roof counts min/mean/max", probes[:, 0].min(), probes[:, 0].mean(), probes[:, 0].max())
    print("all probes without penetration", len(probes))
    print("bubble layers max, multilayer fraction among aerated columns",
          layers.max(), np.count_nonzero(layers > 1)/np.count_nonzero(layers))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    audit(parser.parse_args().folder)
