"""Glass pipeline comparison including spatial filtering, flow and explicit transfers."""
import argparse
import json
import time
from pathlib import Path

from compare_sequences import cv, np, read, sequence
from hdr_sequence import SpatialFilter, FieldHistory, DielectricHistory


def compare(root, reference=None):
    files = sequence(root/'raw')
    if len(files) < 2:
        raise ValueError("At least two frames required")
    if reference:
        from compare_pixel_budget import metadata
        a,b = metadata(root),metadata(reference)
        if (any(a[k]!=b[k] for k in ('width','height','frames','start','fps','integrator'))
                or a['inputs'][0]['sha256']!=b['inputs'][0]['sha256']
                or a['seed']==b['seed'] or a['samples']>=b['samples']):
            raise ValueError("Need matched higher-spp independent reference")
    report = dict(frames=len(files))
    baseline = {}
    for mode in ('hybrid','cuda','combined'):
        times, diffs, errors = [], [], []
        previous = None
        with SpatialFilter('cuda') as engine:
            engine.start_primary(False)
            state = FieldHistory(engine,required=True)
            split = DielectricHistory()
            for i in sorted(files):
                def layer(key):
                    return read(root/key/files[i].name)
                def scalar(key):
                    return cv.imread(str(root/key/files[i].name),cv.IMREAD_UNCHANGED)
                rgb,reflected = layer('raw'),layer('reflection_raw')
                paths = layer('transmission_motion'),layer('reflection_motion')
                aux = (layer('albedo'),layer('normal')) if (root/'albedo').is_dir() else None
                var = scalar('normal_variance') if (root/'normal_variance').is_dir() else None
                glass = scalar('glass_id')
                start = time.perf_counter()
                if mode=='hybrid':
                    current = engine.filter_frame(rgb,aux)
                    y = split.update(rgb,reflected,current,var,*paths,glass,state)
                else:
                    y,branches = state.glass_frame(rgb,reflected,aux,paths,var,glass,mode=='cuda')
                times.append((time.perf_counter()-start)*1000)
                if mode=='cuda':
                    np.testing.assert_array_equal(y,branches[0]+branches[1])
                if mode=='hybrid':
                    baseline[i] = y
                else:
                    diff = np.abs(y-baseline[i])
                    diffs.append((diff.mean(dtype=np.float64),float(diff.max())))
                if reference:
                    residual = y-read(reference/'raw'/files[i].name)
                    errors.append([np.abs(residual).mean(dtype=np.float64),
                                   0 if previous is None else np.abs(residual-previous).mean(dtype=np.float64)])
                    previous = residual
            row = dict(ms=float(np.median(times[1:])),upload=engine.uploaded,download=engine.downloaded)
            if errors:
                row.update(mae=float(np.mean(errors,axis=0)[0]),delta_mae=float(np.mean(errors[1:],axis=0)[1]))
            if diffs:
                row.update(diff=float(np.mean(diffs,axis=0)[0]),max_diff=max(x[1] for x in diffs))
            report[mode] = row
    return report


if __name__=='__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('root',type=Path)
    cli.add_argument('--reference',type=Path)
    print(json.dumps(compare(**vars(cli.parse_args())),indent=2,allow_nan=False))
