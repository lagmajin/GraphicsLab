"""Compare overlapping light histories in linear EXRs, before tonemapping."""
import argparse
import csv
import json
from pathlib import Path

import numpy as np
from lens_study import PAGE, frames, preview


def rms(x):
    return float(np.sqrt(np.mean(x*x)))


def evaluate(root, out):
    out.mkdir(parents=True, exist_ok=True)
    runs, metrics = {}, {}
    labels = {'shared':'反射面のみ', 'split':'光源別 FP32',
              'half':'光源別 FP16', 'reference':'128レイ・履歴なし'}
    images = {}
    for key in labels:
        images[key] = np.stack(list(frames(root/key)))
        if images[key].shape != (25,108,192,3):
            raise ValueError(key)
    for key in [*labels, 'full4k', 'half4k']:
        folder = root/key
        if key not in labels and not folder.exists():
            continue
        cfg = json.loads((folder/'run.json').read_text(encoding='utf-8-sig'))
        with (folder/'frame_gpu.csv').open(encoding='utf-8-sig') as f:
            times = [float(r['total_ms']) for r in csv.DictReader(f)]
        size = cfg['ghostHistoryBytes']
        if size > cfg['ghostHistoryBudgetMiB']*2**20:
            raise ValueError('History budget exceeded')
        stats = metrics[key] = dict(historyMiB=size/2**20, scale=cfg['ghostPairScale'],
                                    ms=float(np.median(times[1:])))
        if key not in labels:
            means = []
            for im in frames(folder):
                if im.shape != (2160,3840,3) or im.max() <= 0:
                    raise ValueError('Invalid UHD frame')
                means.append(float(im.mean()))
            if len(means) != 3:
                raise ValueError('Missing UHD frames')
            stats['means'] = means
            continue
        x = images[key]
        diff = x-images['reference']
        # OpenCV reads BGR. The blue emitter passes behind the red one.
        stats.update(rms=rms(diff), crossingBlueRms=rms(diff[12,:,:,0]),
                     crossingBlueMean=float(x[12,:,:,0].mean()))
        runs[key] = dict(name=labels[key],ms=stats['ms'],images=[preview(im,.45) for im in x])
    rel = rms(images['half']-images['split'])/rms(images['split'])
    metrics['half']['relativeRmsVsSplit'] = rel
    if rel > .005 or metrics['half']['crossingBlueRms'] >= metrics['shared']['crossingBlueRms']:
        raise ValueError(metrics)
    page = PAGE.replace("['off','all']", "['shared','half']").replace(
        'tick.max=data.n-1;', 'tick.max=data.n-1;tick.value=12;')
    data = dict(runs=runs,n=25,title='光源が交差するときのゴースト',
                info='ダブルガウス型　・　24 fps　・　13枚目で赤い球が青い球の手前を通過')
    (out/'index.html').write_text(page.replace('DATA_HERE', json.dumps(data)),encoding='utf8')
    (out/'metrics.json').write_text(json.dumps(metrics,indent=2),encoding='utf8')
    print(metrics)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root',type=Path)
    parser.add_argument('out',type=Path)
    args = parser.parse_args()
    evaluate(args.root,args.out)
