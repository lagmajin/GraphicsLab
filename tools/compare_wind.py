"""Measure vegetation history on paired EXR sequences with identical raw paths."""
import argparse
import json
from pathlib import Path

import numpy as np

from compare_sequences import read, sequence


def compare(base, tracked, reference):
    runs = [json.loads((p/'run.json').read_text(encoding='utf-8-sig'))
            for p in (base, tracked, reference)]
    for key in ('width','height','fps','start','frames','integrator'):
        if len({r[key] for r in runs}) != 1:
            raise ValueError('Mismatched '+key)
    if (runs[0].get('windMotion') or not runs[1].get('windMotion')
            or runs[0]['seed'] != runs[1]['seed'] or runs[0]['samples'] != runs[1]['samples']
            or runs[2]['seed'] == runs[0]['seed'] or runs[2]['samples'] <= runs[0]['samples']):
        raise ValueError('Need matching camera-only / wind pairs and independent higher-spp reference')
    files = sequence(reference/'raw')
    if len(files) < 2 or len(files) != runs[0]['frames']:
        raise ValueError('Incomplete reference')
    prev = None
    totals = [{}, {}]
    moving_count = edge_count = 0
    for idx in sorted(files):
        name = files[idx].name
        if not np.array_equal(read(base/'raw'/name), read(tracked/'raw'/name)):
            raise ValueError('Raw images differ at '+name)
        ref = read(files[idx])
        color = read(reference/'albedo'/name)
        errors = [read(p/'denoised'/name)-ref for p in (base,tracked)]
        if prev is not None:
            # Use the same mask for both outputs. Wind changes the vector
            # relative to camera projection. Albedo changes isolate edges.
            diff = read(tracked/'primary_motion'/name)-read(base/'primary_motion'/name)
            moving = np.linalg.norm(diff[...,:2],axis=-1) > .1
            edges = moving & (np.abs(color-prev[1]).mean(axis=2) > .025)
            moving_count += int(moving.sum())
            edge_count += int(edges.sum())
            trail = prev[0]-ref
            scale = np.maximum(1e-5, np.linalg.norm(trail,axis=2))
        for j, e in enumerate(errors):
            def record(key, values):
                pair = totals[j].setdefault(key, [0.,0])
                pair[0] += float(values.sum(dtype=np.float64))
                pair[1] += values.size
            record('frame_mae', abs(e))
            if prev is not None:
                delta = abs(e-prev[2][j])
                record('frame_delta',delta)
                record('motion_mae',abs(e[moving]))
                record('motion_delta',delta[moving])
                record('edge_error',abs(e[edges]))
                # Positive projection toward the previous reference color.
                # A proxy for lag, also sensitive to noise and spatial blur.
                lag = np.maximum(0, (e*trail).sum(axis=-1)/scale)
                record('edge_lag',lag[edges])
        prev = (ref,color,errors)
    if not edge_count:
        raise ValueError('No moving vegetation edges detected')
    data = dict(frames=len(files),spp=runs[0]['samples'],reference_spp=runs[2]['samples'],
                moving_pixels=moving_count, edge_pixels=edge_count)
    for label, row in zip(('camera_only','deformation'),totals):
        data[label] = {key:s/n for key,(s,n) in row.items()}
    return data


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('base','tracked','reference'):
        parser.add_argument(name,type=Path)
    args = parser.parse_args()
    print(json.dumps(compare(args.base,args.tracked,args.reference),indent=2))
