"""Validate Studio particle caches and compare the resulting piles."""
import argparse
import numpy as np
from scenes import (ROOT, HEADER, LEGACY_HEADER, LIMITS, MODELS, SCENES,
                    SAND_KEYS, SNOW_KEYS, clip_name, defaults)


def check(path, settling=False):
    with path.open('rb') as stream:
        magic = stream.read(4)
        scene = 'pour'
        settings = defaults('dry')
        settings['radius'] = 0
        model = 'sand'
        if magic == b'MPM3':
            scene_id, model_id, *values = HEADER.unpack(stream.read(HEADER.size))
            assert scene_id < len(SCENES) and model_id < len(MODELS), 'Unknown scene or model'
            scene = SCENES[scene_id]
            model = MODELS[model_id]
            settings = dict(zip(LIMITS, values))
            settings['model'] = model
        elif magic == b'MPM2':
            scene_id, *values = LEGACY_HEADER.unpack(stream.read(LEGACY_HEADER.size))
            scene = SCENES[scene_id]
            settings = defaults('dry')
            settings.update(dict(zip(SAND_KEYS, values)))
            settings['model'] = 'sand'
        elif magic != b'MPM1':
            raise ValueError('Unknown cache version')
        active = SNOW_KEYS if model == 'snow' else SAND_KEYS
        for key, (lo, hi) in LIMITS.items():
            if key not in active:
                assert settings[key] == 0, key
            elif key == 'radius' and scene != 'dome':
                assert settings[key] == 0
            else:
                assert np.float32(lo) <= settings[key] <= np.float32(hi), key
        previous = 0
        peak = 0.
        runoff = []
        tail_speed = []
        tail_height = []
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
            if settling and 400 <= tick <= 500:
                # Estimate the moving surface without the fast falling jet.
                profile = np.zeros(240)
                slow = abs(vy) < .45
                np.maximum.at(profile, x[slow].astype(int), y[slow])
                top = np.convolve(profile, np.ones(5)/5, 'same')[x.astype(int)]
                depth = top - y
                moving = slow & (vy < 0) & (abs(vx) > .08) & (top > 8)
                runoff.append((np.count_nonzero(moving & (depth > -1) & (depth < 3)),
                               np.count_nonzero(moving & (depth > 6))))
            if settling and tick == 600:
                start = state[:, :2].copy()
            if settling and tick > 600:
                tail_speed.append(speed.mean())
                tail_height.append(y.mean())
            peak = max(peak, speed.mean())
            previous = n
        assert not stream.read(1)
        width = np.quantile(x, 0.99) - np.quantile(x, 0.01)
        standard = (model == 'sand' and scene == 'pour' and
                    all(abs(settings[k]-v) < 1e-6 for k, v in defaults('dry').items()
                        if k not in ('radius', 'model')))
        if settling:
            assert standard, 'Settling thresholds require the default dry pour'
            skin, core = np.mean(runoff, axis=0)
            print(f'{path.stem}: mean sliding points at ticks 400-500, skin {skin:.1f}, core {core:.1f}')
            assert skin > 190 and skin > 1.7*core, 'Expected a flowing surface over a quieter core'
            # Fixed 40 x 10 window at the base, in solver coordinates.
            density = np.count_nonzero((abs(x-120) < 20) & (y < 13)) / 400
            print(f'{path.stem}: base density {density:.3f}, last 2s mean speed '
                  f'{np.mean(tail_speed):.6f}, vertical COM range {np.ptp(tail_height):.5f}')
            # Stable cache order lets us detect drifting surface patches
            # even when opposite motions cancel in the center of mass.
            drift = np.linalg.norm(state[:, :2] - start, axis=1)
            movers = np.count_nonzero(drift > .1)
            print(f'{path.stem}: {movers}/{n} moved over 0.1 cell from 10s to 12s')
            assert movers < .02*n, 'Excess late drift'
            assert 3 < density < 4.5, 'Unexpected packing at the base'
            assert np.mean(tail_speed) < 0.0005 and np.ptp(tail_height) < 0.025, 'Residual motion'
        if standard:
            assert speed.mean() < 0.05*peak and 15 < y.max() < 50 and width > 80
        print(f'{path.stem}: {n} points, 98% width {width:.2f}, height {y.max()-3:.2f}, '
              f'peak/final mean speed {peak:.4f}/{speed.mean():.4f}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('names', type=clip_name, nargs='*', default=['studio'])
    parser.add_argument('--settling', action='store_true', help='Check packing and rest for a fresh default dry pour')
    args = parser.parse_args()
    for name in args.names:
        check(ROOT/'build'/f'{name}.mpm', args.settling)
