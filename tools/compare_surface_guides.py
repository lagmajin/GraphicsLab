"""Paired denoiser comparison on identical EXRs with two independent references."""
import argparse
import json
from pathlib import Path
from time import perf_counter

from compare_sequences import cv, np, read, sequence
from hdr_sequence import SpatialFilter, save_exr, temporal
from compare_pixel_budget import metadata


def check_runs(runs):
    source, a, b = runs
    for key in ('width', 'height', 'start', 'frames', 'fps', 'backend', 'integrator'):
        if len({r[key] for r in runs}) != 1:
            raise ValueError(f'Different {key}')
    if source['frames'] < 2 or not all(r['linear'] for r in runs):
        raise ValueError('Need at least two linear frames')
    if len({r['seed'] for r in runs}) != 3 or not (a['samples'] == b['samples'] > source['samples']):
        raise ValueError('Need distinct seeds and equal higher-spp references')
    if not source.get('oidnGuides') or any(r.get('adaptivePixels') for r in (a,b)):
        raise ValueError('Need surface guides and fixed-spp references')
    if source.get('splitDielectric') or source.get('specularMotion') or source.get('varianceHistoryGuide'):
        raise ValueError('This replay isolates ordinary optical-flow history')
    # Shared scene, baked geometry, shader and external maps. Extra sampler files
    # used only for adaptive input need not be present on the fixed references.
    def common(run):
        return [(x['file'], x['sha256']) for x in run['inputs']
                if x['file'] not in ('pixel_budget.hlsli', 'primary_motion.py', 'hdr_sequence.py', 'render_sequence.ps1')]
    if not common(a) == common(b) == common(source):
        raise ValueError('Different renderer, geometry, or scene inputs')


def measure(image, a, b, previous=None):
    # Keep signed products: a finite estimate can be negative.
    if image.shape != a.shape or a.shape != b.shape:
        raise ValueError('Image shape mismatch')
    da = image.astype(np.float64) - a
    db = image.astype(np.float64) - b
    def metrics(x, y, prefix):
        return {prefix+'mae': float(np.mean(np.abs((x+y)*0.5))),
                prefix+'cross_mse': float(np.mean(x*y))}
    result = metrics(da, db, '')
    if previous is not None:
        result.update(metrics(da-previous[0], db-previous[1], 'delta_'))
    return result, (da, db)


def compare(source, ref_a, ref_b, out, export=False):
    runs = [metadata(p) for p in (source, ref_a, ref_b)]
    check_runs(runs)
    meta = runs[0]
    frames = range(meta['start'], meta['start'] + meta['frames'])
    files = [sequence(p) for p in (source/'raw', source/'albedo', source/'normal',
                                    ref_a/'raw', ref_b/'raw')]
    if any(sorted(f) != list(frames) for f in files):
        raise ValueError('Frame range mismatch')
    out.mkdir(parents=True, exist_ok=False)
    paths = sequence(source/'primary_motion') if meta.get('primaryMotion') else None
    if paths and sorted(paths) != list(frames):
        raise ValueError('Incomplete primary motion sequence')
    modes = ('color', 'surface', 'blend') + (('primary',) if paths else ())
    last_path = None
    history, previous, residuals = {}, {}, {}
    rows = {key: [] for key in modes}
    seconds = dict(color=0., surface=0.)
    if export:
        for mode in modes:
            (out/mode).mkdir()
    seq = json.loads((source/"sequence.json").read_text())
    device = seq.get("oidnDevice", "cpu")
    resident = paths and seq.get("temporalDevice") == "cuda"
    with SpatialFilter(device if device != "none" else "auto") as engine:
        if resident:
            engine.start_primary(seq.get("halfGuideTransfer", False))
        for i in frames:
            raw, albedo, normal, a, b = (read(f[i]) for f in files)
            if raw.shape != (meta['height'], meta['width'], 3):
                raise ValueError('Image dimensions differ from manifest')
            if albedo.min() < 0 or albedo.max() > 1.00001 or np.abs(normal).max() > 1.00001:
                raise ValueError('Invalid guide range')
            current = {}
            for key, aux in [('color', None), ('surface', (albedo, normal))]:
                start = perf_counter()
                current[key] = engine.apply(raw, aux)
                seconds[key] += perf_counter()-start
            current['blend'] = .5*current['color'] + .5*current['surface']
            if paths:
                motion = read(paths[i])
                current['primary'] = engine.finish_primary(motion, True) if resident else current['blend']
            for key in modes:
                y = current[key]
                if key in previous and not (resident and key == 'primary'):
                    options = dict(path=motion, previous_path=last_path, primary=True) if key == 'primary' else {}
                    y = temporal(y, previous[key], history[key], **options)
                history[key], previous[key] = y, current[key]
                row, residuals[key] = measure(y, a, b, residuals.get(key))
                rows[key].append(dict(frame=i, **row))
                if export:
                    save_exr(out/key/files[0][i].name, y)
            if paths:
                last_path = motion
            if i == frames.start + len(frames)//2:
                panels = []
                for label, image in [('Color',history['color']), ('Blend',history['blend']),
                                     ('Reference mean',.5*a+.5*b)]:
                    x = np.maximum(image[..., ::-1], 0)
                    panel = np.ascontiguousarray(np.uint8(255*(x/(1+x))**(1/2.2)))
                    cv.rectangle(panel,(0,0),(165,26),(20,20,20),-1)
                    cv.putText(panel,label,(8,18),cv.FONT_HERSHEY_SIMPLEX,.5,(245,)*3,1,cv.LINE_AA)
                    panels.append(panel)
                if not cv.imwrite(str(out/'comparison.png'), np.hstack(panels)):
                    raise OSError(out)
    means = {key:{m:float(np.mean([r[m] for r in data if m in r]))
                  for m in data[-1] if m != 'frame'} for key,data in rows.items()}
    reduction = {k:100*(1-means['blend'][k]/v) if v > 0 else None
                 for k,v in means['color'].items()}
    summary = dict(scene=meta['scene'], frames=len(frames), width=meta['width'], height=meta['height'],
                   seeds=[r['seed'] for r in runs], samples=[r['samples'] for r in runs],
                   means=means, reduction_percent=reduction, spatial_seconds=seconds, rows=rows)
    if paths:
        summary["primary_vs_blend_percent"] = {
            k:100*(1-means["primary"][k]/v) if v > 0 else None
            for k,v in means["blend"].items()}
    (out/'summary.json').write_text(json.dumps(summary, indent=2, allow_nan=False))
    print(meta['scene'], reduction)


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    for name in ('source','ref_a','ref_b','out'):
        cli.add_argument(name, type=Path)
    cli.add_argument('--export', action='store_true', help='Also write all filtered EXRs')
    compare(**vars(cli.parse_args()))
