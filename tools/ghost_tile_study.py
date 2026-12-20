"""Validate sparse history, including tile seams, pool exhaustion and UHD timing."""
import csv
import json
import sys
from pathlib import Path

import numpy as np
from lens_study import PAGE, frames, preview
import cv2


def study(root):
    results = {}
    runs = {name: dict(name=label,images=[]) for name,label in
            [('dense','全層'),('tiles','疎なタイル'),('diff','絶対差 × 10')]}
    for key, baseline in [('tiles','dense'), ('smallTiles','small'), ('overflow','small')]:
        modes = {}
        for name in (key, baseline):
            folder = root/name
            cfg = json.loads((folder/'run.json').read_text(encoding='utf-8-sig'))
            with (folder/'frame_gpu.csv').open(encoding='utf-8-sig') as f:
                rows = list(csv.DictReader(f))
            if len(rows) != 5 or cfg['ghostSourceGroups'] != 6:
                raise ValueError(name)
            size = cfg['ghostHistoryBytes']/2**20
            if size > cfg['ghostHistoryBudgetMiB']:
                raise ValueError('History budget exceeded')
            stats = modes[name] = dict(MiB=size, scale=cfg['ghostPairScale'],
                    medianMs=float(np.median([float(r['total_ms']) for r in rows[1:]])))
            if name == key:
                pages = [int(r['ghost_active_pages']) for r in rows]
                capacity = cfg['ghostPageCapacity']
                stats.update(requestedPages=pages,capacity=capacity)
                if min(pages) <= 0 or (key == 'overflow' and min(pages) <= capacity):
                    raise ValueError(stats)
                if key != 'overflow' and max(pages)>capacity:
                    raise ValueError(stats)
        if modes[key]['scale'] != modes[baseline]['scale']:
            raise ValueError('Unmatched grid resolutions')
        errors, energy = [], []
        for x,y in zip(frames(root/key),frames(root/baseline),strict=True):
            if x.shape != y.shape or y.mean() <= 0 or x.mean() <= 0:
                raise ValueError(key)
            errors.append(float(np.sqrt(np.mean((x-y)**2)/np.mean(y*y))))
            energy.append(float(x.mean()/y.mean()))
            if key == 'tiles':
                for name,image in [('dense',y),('tiles',x),('diff',np.abs(x-y)*10)]:
                    thumb = cv2.resize(image,(640,360),interpolation=cv2.INTER_AREA)
                    runs[name]['images'].append(preview(thumb,.45))
                    runs[name]['ms'] = modes[name]['medianMs'] if name in modes else 0
        if len(errors)!=5 or (key=='smallTiles' and max(errors)>.001) or (key=='overflow' and errors[0]>.001):
            raise ValueError((key,errors))
        results[key]=dict(modes=modes,relativeRms=errors,meanRatio=energy)
    (root/'tiles.json').write_text(json.dumps(results,indent=2),encoding='utf8')
    t = results['tiles']['modes']
    data = dict(runs=runs,n=5,title='6光源のゴースト履歴　／　4K',
                info=f"全層 {t['dense']['MiB']:.1f} MiB　・　疎なタイル {t['tiles']['MiB']:.1f} MiB　・　両方式とも格子間隔 {t['tiles']['scale']} px　・　640×360 縮小表示")
    page = PAGE.replace("['off','all']", "['dense','tiles']").replace(
        "item.ms.toFixed(1)+' ms'", "item.ms ? item.ms.toFixed(1)+' ms' : '線形RGB'")
    (root/'index.html').write_text(page.replace('DATA_HERE',json.dumps(data)),encoding='utf8')
    print(results)


if __name__=='__main__':
    study(Path(sys.argv[1]))
