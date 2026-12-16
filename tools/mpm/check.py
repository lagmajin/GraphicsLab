"""Validate Studio particle caches and compare the resulting piles."""
import argparse
import numpy as np
from scenes import ROOT, HEADER, LIMITS, SCENES, clip_name, defaults


def check(path):
    with path.open('rb') as stream:
        magic = stream.read(4)
        scene = 'pour'
        settings = defaults('dry')
        settings['radius'] = 0
        if magic == b'MPM2':
            scene_id, *values = HEADER.unpack(stream.read(HEADER.size))
            scene = SCENES[scene_id]
            settings = dict(zip(LIMITS, values))
            for key, (lo, hi) in LIMITS.items():
                if key == 'radius' and scene != 'dome':
                    assert settings[key] == 0
                else:
                    assert np.float32(lo) <= settings[key] <= np.float32(hi), key
        elif magic != b'MPM1':
            raise ValueError('Unknown cache version')
        previous = 0
        peak = 0.
        for tick in range(1, 721):
            n = int.from_bytes(stream.read(4), 'little')
            assert 0 < n <= 10000 and n >= previous, tick
            if tick > 350 or (scene == 'column' and tick > 1):
                assert n == previous, tick
            state = np.fromfile(stream, '<f4', n*4).reshape(n, 4)
            assert np.isfinite(state).all(), tick
            x, y, vx, vy = state.T
            assert x.min() >= 2 and x.max() <= 237 and y.min() >= 3 and y.max() <= 109, tick
            speed = np.hypot(vx, vy)
            assert speed.max() <= 2.601, tick
            if scene == 'dome':
                assert np.hypot(x-120, y-3).min() >= settings['radius'] - 1e-4, tick
            if tick == 1:
                if scene == 'column':
                    assert n == 8192 and 66 < y.max() < 68
                else:
                    assert abs(vy.mean() + 0.8 + settings['gravity']) < 0.001
                    assert abs(vx.mean()) < 0.001
                    if scene == 'jets':
                        assert ((x-120)*vx < 0).all()
            peak = max(peak, speed.mean())
            previous = n
        assert not stream.read(1)
        width = np.quantile(x, 0.99) - np.quantile(x, 0.01)
        if scene == 'pour' and all(abs(settings[k]-v) < 1e-6 for k,v in defaults('dry').items() if k != 'radius'):
            assert speed.mean() < 0.05*peak and 15 < y.max() < 50 and width > 80
        print(f'{path.stem}: {n} points, 98% width {width:.2f}, height {y.max()-3:.2f}, '
              f'peak/final mean speed {peak:.4f}/{speed.mean():.4f}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('names', type=clip_name, nargs='*', default=['studio'])
    for name in parser.parse_args().names:
        check(ROOT/'build'/f'{name}.mpm')
