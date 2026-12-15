"""Check a Studio bake without requiring a GPU or the Windows renderer."""
from pathlib import Path
import numpy as np


def check(path):
    with path.open('rb') as stream:
        assert stream.read(4) == b'MPM1'
        previous = 0
        for tick in range(1, 721):
            n = int.from_bytes(stream.read(4), 'little')
            assert 0 < n <= 10000 and n >= previous, tick
            if tick > 350:
                assert n == previous, tick
            state = np.fromfile(stream, '<f4', n*4).reshape(n, 4)
            assert np.isfinite(state).all(), tick
            x, y, vx, vy = state.T
            assert x.min() >= 2 and x.max() <= 237 and y.min() >= 3 and y.max() <= 109, tick
            speed = np.hypot(vx, vy)
            assert speed.max() <= 2.601, tick
            if tick == 1:
                # One frame of free fall before any contact.
                assert abs(vy.mean() + 0.8 + 0.018) < 0.001
                assert abs(vx.mean()) < 0.001
            if tick == 350:
                moving = speed.mean()
                assert moving > 0.1
            previous = n
        assert not stream.read(1)
        assert speed.mean() < 0.05*moving
        assert 15 < y.max() < 50
        assert np.quantile(x, 0.99)-np.quantile(x, 0.01) > 80
        print(f'{n} particles, mean speed {moving:.4f} -> {speed.mean():.4f} grid units/frame')


if __name__ == '__main__':
    check(Path(__file__).resolve().parents[2]/'build/studio.mpm')
