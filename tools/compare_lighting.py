"""Compare raw sequence lighting estimators against a higher-spp EXR run."""
import argparse
import json
from pathlib import Path

import numpy as np

from compare_sequences import errors, read, sequence


def run_info(folder):
    return json.loads((folder/'run.json').read_text(encoding='utf-8-sig'))


def compare(reference, candidates):
    ref = run_info(reference)
    refs = sequence(reference/'raw')
    if not ref['linear'] or len(refs) != ref['frames']:
        raise ValueError('Incomplete linear reference')
    settings = ('width','height','start','frames','fps','integrator','indirectOnly','backend','linear')
    rows = []
    legacy = {}
    for path in candidates:
        run = run_info(path)
        files = sequence(path/'raw')
        if (files.keys() != refs.keys() or any(run[k] != ref[k] for k in settings)
                or (path/'scene.json').read_bytes() != (reference/'scene.json').read_bytes()
                or run['samples'] >= ref['samples'] or run['seed'] == ref['seed']):
            raise ValueError(f'{path} needs a matched independent higher-spp reference')
        if run['lightingMode'] == 'legacy':
            legacy[run['seed'],run['samples']] = files
    for path in candidates:
        run = run_info(path)
        files = sequence(path/'raw')
        paired = legacy.get((run['seed'],run['samples']))
        maximum = 0.
        previous = None
        stats = []
        for i in sorted(refs):
            frame = read(files[i])
            target = read(refs[i])
            metrics, previous = errors(frame,target,previous)
            metrics['mean_rgb'] = float(frame.mean(dtype=np.float64))
            metrics['reference_mean_rgb'] = float(target.mean(dtype=np.float64))
            stats.append(metrics)
            if paired is not None and run['lightingMode'] == 'pruned':
                maximum = max(maximum, float(np.abs(frame-read(paired[i])).max()))
        row = {k:run[k] for k in ('lightingMode','samples','seed','rawOutputIntervalMs',
                                   'renderProcessMs','skipCausticPhotons')}
        if paired is not None and run['lightingMode'] == 'pruned':
            row['max_difference_from_legacy'] = maximum
        for k in stats[0]:
            values = [m[k] for m in stats if m[k] is not None]
            row[k] = float(np.mean(values)) if values else None
        rows.append(row)
    return dict(scene=ref['scene'],backend=ref['backend'],resolution=[ref['width'],ref['height']],
                frames=len(refs),indirectOnly=ref['indirectOnly'],referenceSamples=ref['samples'],
                referenceSeed=ref['seed'],results=rows)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('reference',type=Path)
    parser.add_argument('candidates',nargs='+',type=Path)
    args = parser.parse_args()
    print(json.dumps(compare(args.reference,args.candidates),indent=2))
