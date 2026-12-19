"""Compare synchronized MPM caches or run a one-variable experiment."""
import argparse
import base64
import csv
import json
from pathlib import Path
import subprocess
import sys

import numpy as np

from check import check
from scenes import (ROOT, SCENES, MODELS, HEADER, LEGACY_HEADER, LIMITS,
                    SAND_KEYS, clip_name, options, defaults)

BUILD = ROOT / 'build'
FIELDS = ('tick', 'seconds', 'points', 'width98', 'height99', 'mean_speed', 'wall_points')


def measure(state, tick):
    x, y, vx, vy = state.T
    lo, hi = np.quantile(x, [.01, .99])
    return [tick, tick/60, len(x), float(hi-lo), float(np.quantile(y, .99)-3),
            float(np.hypot(vx, vy).mean()), int(np.count_nonzero((x <= 3.5) | (x >= 235.5)))]


def snapshot(state):
    # Four two-bit occupancy levels per byte, fixed grid across all runs.
    x, y = state[:, :2].astype(int).T
    count = np.bincount(x + 240*y, minlength=240*112)
    bins = np.minimum(count, 3).astype(np.uint8).reshape(-1, 4)
    return base64.b64encode((bins @ np.array([1, 4, 16, 64], np.uint8)).tobytes()).decode()


def read(path):
    check(path)
    with path.open('rb') as f:
        magic = f.read(4)
        if magic == b'MPM3':
            scene_id, model_id, *values = HEADER.unpack(f.read(HEADER.size))
            scene = SCENES[scene_id]
            model = MODELS[model_id]
            settings = dict(zip(LIMITS, values))
            settings['model'] = model
        elif magic == b'MPM2':
            scene_id, *values = LEGACY_HEADER.unpack(f.read(LEGACY_HEADER.size))
            scene = SCENES[scene_id]
            settings = defaults('dry')
            settings.update(dict(zip(SAND_KEYS, values)))
            settings['model'] = 'sand'
        else:
            raise ValueError('MPM2 or MPM3 caches required for comparison with recorded settings')
        rows, images = [], []
        for tick in range(1, 721):
            n = int.from_bytes(f.read(4), 'little')
            state = np.fromfile(f, '<f4', n*4).reshape(n, 4)
            rows.append(measure(state, tick))
            if tick == 1 or tick % 6 == 0:
                images.append(snapshot(state))
    return dict(name=clip_name(path.stem), scene=scene, model=model,
                settings=settings, rows=rows, frames=images)


def difference(runs):
    first = runs[0]
    if any(run['scene'] != first['scene'] for run in runs):
        raise ValueError('Choose clips from the same scene')
    if any(run['model'] != first['model'] for run in runs):
        raise ValueError('Choose clips with the same material model')
    return [key for key in LIMITS if len({r['settings'][key] for r in runs}) > 1]


def report(names, target):
    runs = [read(BUILD / (name+'.mpm')) for name in names]
    changed = difference(runs)
    template = Path(__file__).with_name('compare.html').read_text(encoding='utf8')
    data = json.dumps(dict(changed=changed, runs=runs), separators=(',', ':'), allow_nan=False)
    target.write_text(template.replace('__REPORT__', data.replace('<', r'\u003c')), encoding='utf8')
    with target.with_suffix('.csv').open('w', newline='', encoding='utf8') as out:
        writer = csv.writer(out)
        writer.writerow(['clip', 'scene', 'model', *LIMITS, *FIELDS])
        for run in runs:
            prefix = [run['name'], run['scene'], run['model'],
                      *[run['settings'][k] for k in LIMITS]]
            writer.writerows(prefix + row for row in run['rows'])
    print(target)


def sweep(scene, key, values, prefix):
    jobs = []
    for i, value in enumerate(values, 1):
        args = ['--scene', scene, '--name', f'{prefix}-{i}', '--'+key, str(value)]
        _, settings, path = options(args)
        if path.exists():
            raise ValueError(f'{path.name} exists. Choose another --name.')
        jobs.append((args, settings[key], path.stem))
    if len({np.float32(x) for _, x, _ in jobs}) != len(jobs):
        raise ValueError('Use distinct parameter values')
    for args, _, _ in jobs:
        subprocess.run([sys.executable, str(Path(__file__).with_name('bake.py')), *args], check=True)
    return [name for _, _, name in jobs]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('clips', nargs='*', type=clip_name)
    parser.add_argument('--name', type=clip_name, default='comparison')
    parser.add_argument('--scene', choices=SCENES)
    parser.add_argument('--sweep', nargs='+', metavar='PARAM_OR_VALUE')
    args = parser.parse_args()
    try:
        if args.sweep:
            key, *values = args.sweep
            if args.clips or key not in LIMITS or not 2 <= len(values) <= 4:
                parser.error('Use --sweep PARAM VALUE VALUE [VALUE ...] with 2–4 values and no clips')
            args.clips = sweep(args.scene or 'column', key, values, args.name)
        elif args.scene or not 2 <= len(args.clips) <= 4 or len(set(args.clips)) != len(args.clips):
            parser.error('Choose 2–4 distinct clips or use --sweep')
        report(args.clips, BUILD / (args.name+'.html'))
    except (ValueError, OSError, AssertionError, subprocess.CalledProcessError) as err:
        parser.error(str(err) or 'Invalid cache')


if __name__ == '__main__':
    main()
