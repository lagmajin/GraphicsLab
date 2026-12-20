"""Compare fixed and variable ghost tiles using matched linear EXRs."""
import csv
import json
from pathlib import Path
import sys

import os
os.environ['OPENCV_IO_ENABLE_OPENEXR']='1'
import cv2
import numpy as np
from lens_study import PAGE, frames, preview


def study(fixed, variable, out, sampling=False):
    out.mkdir(exist_ok=True, parents=True)
    runs, stats = {}, {}
    for name, folder, label in [('fixed',fixed,'固定'),('variable',variable,'可変')]:
        cfg = json.loads((folder/'run.json').read_text(encoding='utf-8-sig'))
        with (folder/'frame_gpu.csv').open(encoding='utf-8-sig') as f:
            rows = list(csv.DictReader(f))
        active = sum(int(r.get('ghost_active_pages',0)) for r in rows)
        coarse = sum(int(r.get('ghost_coarse_pages',0)) for r in rows)
        if max(int(r.get('ghost_active_pages',0)) for r in rows)>cfg['ghostPageCapacity']:
            raise ValueError('Page budget exceeded')
        if sampling:
            if not cfg['ghostStratified'] or cfg['ghostExplore'] != (4 if name=='fixed' else 1):
                raise ValueError(name)
            label = '全経路' if name=='fixed' else '適応追跡'
        elif not active:
            raise ValueError('Missing tile counters')
        ms = float(np.median([float(r['total_ms']) for r in rows[1:]]))
        stats[name] = dict(active=active,coarse=coarse,ms=ms,scale=cfg['ghostPairScale'])
        runs[name] = dict(name=label,ms=ms,images=[])
    if not sampling and not 0 < stats['variable']['coarse'] < stats['variable']['active']:
        raise ValueError('Both resolutions required')
    if stats['fixed']['scale'] != stats['variable']['scale']:
        raise ValueError('Grid spacing mismatch')
    runs['diff'] = dict(name='絶対差 × 20',ms=0,images=[])
    errors = []
    for x,y in zip(frames(fixed),frames(variable),strict=True):
        lum = x @ np.array([.0722,.7152,.2126])
        g = np.abs(np.diff(lum,axis=0,prepend=lum[:1])) + np.abs(np.diff(lum,axis=1,prepend=lum[:,:1]))
        masks = [lum>=np.percentile(lum,95),g>=np.percentile(g,95)]
        d = np.sum((x-y)**2,axis=2)
        s = np.sum(x*x,axis=2)
        errors.append([float(np.sqrt(d[m].sum()/s[m].sum())) for m in [slice(None),*masks]])
        for key,im in [('fixed',x),('variable',y),('diff',np.abs(x-y)*20)]:
            runs[key]['images'].append(preview(cv2.resize(im,(640,360),interpolation=cv2.INTER_AREA),.45))
    stats['relativeRms_all_bright_edges'] = errors
    if len(errors)!=5 or np.max(errors)>.02:
        raise ValueError(errors)
    data = dict(title='光源側の適応追跡' if sampling else 'ゴーストの可変解像度',info='4K・6光源・640×360 縮小表示',n=len(errors),runs=runs)
    page = PAGE.replace("['off','all']", "['fixed','variable']").replace("item.ms.toFixed(1)+' ms'", "item.ms ? item.ms.toFixed(1)+' ms' : '線形RGB'")
    (out/'index.html').write_text(page.replace('DATA_HERE',json.dumps(data)),encoding='utf8')
    (out/'metrics.json').write_text(json.dumps(stats,indent=2),encoding='utf8')
    print(stats)


if __name__=='__main__':
    study(*map(Path,sys.argv[1:4]),sampling=sys.argv[4:]==['--sampling'])
