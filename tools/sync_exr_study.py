"""Summarize synchronous frame phases and compare decoded EXR pixels."""
import argparse
import csv
import json
from pathlib import Path

import numpy as np
from quality_study import frames


def summarize(folder):
    cfg = json.loads((folder/'run.json').read_text(encoding='utf-8-sig'))
    with (folder/'frame_gpu.csv').open(encoding='utf-8-sig') as fp:
        rows = list(csv.DictReader(fp))
    if len(rows) < 2 or len(rows)!=len(list((folder/'raw').glob('frame_*.exr'))):
        raise ValueError('Frame count mismatch')
    if [int(r['frame']) for r in rows] != list(range(int(rows[0]['frame']),int(rows[0]['frame'])+len(rows))):
        raise ValueError('Missing frames')
    result = dict(frames=len(rows),wallMs=cfg['sequenceProcessMs'],
                  wallMsPerFrame=cfg['sequenceProcessMs']/len(rows))
    for key in ('setup_ms','main_ms','total_ms','draw_wait_ms','readback_ms','handoff_ms','receiver_wait_ms'):
        x = np.array([float(r[key]) for r in rows[1:]])
        if not np.isfinite(x).all() or np.any(x<0):
            raise ValueError(key)
        result[key] = dict(zip(('p50','p95','max'),np.percentile(x,[50,95,100]).tolist()))
    batch = cfg.get('syncBatch',1)
    if batch>1:
        result['batchSize']=batch
        for key,segment in [('afterSave',rows[batch::batch]),
                            ('insideBatch',[r for i,r in enumerate(rows) if i%batch])]:
            if segment:
                result[key]=dict(zip(('p50','p95','max'),np.percentile(
                    [float(r['total_ms']) for r in segment],[50,95,100]).tolist()))
    writes = folder/'exr_write.csv'
    if writes.exists():
        with writes.open(encoding='utf-8-sig') as fp:
            encoded=list(csv.DictReader(fp))
        for key in ('encode_ms','write_ms'):
            result[key]=dict(zip(('p50','p95','max'),np.percentile(
                [float(r[key]) for r in encoded],[50,95,100]).tolist()))
    return result


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('folders',type=Path,nargs='+')
    p.add_argument('--compare',type=int,default=0)
    p.add_argument('--out',type=Path,required=True)
    args=p.parse_args()
    report={f.name:summarize(f) for f in args.folders}
    if args.compare:
        if len(args.folders)!=2 or args.compare>min(r['frames'] for r in report.values()):
            raise ValueError('Need two sequences with enough matching frames')
        names = [sorted(p.name for p in (f/'raw').glob('frame_*.exr'))[:args.compare]
                 for f in args.folders]
        if names[0]!=names[1]:
            raise ValueError('Frame indices differ')
        a,b=map(frames,args.folders)
        differences=[]
        for i in range(args.compare):
            x,y=next(a),next(b)
            if x.shape!=y.shape:
                raise ValueError('Image size mismatch')
            differences.append(float(np.sqrt(np.mean((x-y)**2)/max(1e-20,np.mean(x*x)))))
        report['maxRelativeRms']=max(differences)
        if report['maxRelativeRms']>1e-4:
            raise ValueError('Unexpected EXR mismatch: '+str(differences))
    args.out.write_text(json.dumps(report,indent=2),encoding='utf8')
    print(report)
