"""Drive a dry sand column with ShaderLabLiquid shore-v1 samples."""
import argparse
import numpy as np
from bake import simulate
from scenes import defaults


def load(path):
    with open(path, encoding='ascii') as src:
        if src.readline().strip() != '# shore-v1 depth_m 60fps 240 columns':
            raise ValueError('Expected shore-v1 water depth')
        h = np.loadtxt(src, dtype=np.float32, delimiter=',')
    if h.shape != (720, 240) or not np.isfinite(h).all() or (h < 0).any():
        raise ValueError('Expected 720 x 240 finite nonnegative depths')
    return h


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('profile')
    parser.add_argument('output', help='New NPZ file with positions and moisture')
    args = parser.parse_args()
    depth = load(args.profile)
    frames = []
    for state, wet in simulate('column', dict(defaults('dry'), radius=0.), shore=depth):
        frames.append(np.column_stack((state[:, :2], wet)))
    with open(args.output, 'xb') as dest:
        np.savez(dest, particles=np.stack(frames), depth=depth)
