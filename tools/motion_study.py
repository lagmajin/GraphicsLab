"""Measure camera-motion residuals against two independently seeded reference sequences."""
import argparse
import csv
import json
import shutil
from pathlib import Path

from quality_viewer import TEMPLATE, preview
import cv2
import numpy as np


def read_meta(folder):
    return json.loads((folder/"run.json").read_text(encoding="utf-8-sig"))


def validate(meta, a, b):
    for k in ("scene","start","frames","width","height","fps","integrator"):
        if meta[k] != a[k] or a[k] != b[k]:
            raise ValueError("Motion study mismatch: "+k)
    if not a["cameraShutter"] or not b["cameraShutter"] or a["samples"] != b["samples"]:
        raise ValueError("Need paired moving shutter references")
    if len({meta["seed"],a["seed"],b["seed"]}) != 3 or meta["frames"] < 2:
        raise ValueError("Need independent seeds and at least two frames")


def image(path, size):
    x = cv2.imread(str(path),-1)
    if x is None or x.shape != size or not np.isfinite(x).all():
        raise ValueError(path)
    return x.astype('f',copy=False)


def mse(x):
    return np.mean(x*x,dtype='d')


def errors(x,a,b):
    mid = .5*(a+b)
    diff = x-mid
    # (x-a)(x-b) = (x-mid)^2 - ((a-b)/2)^2. Keep signed values.
    return diff,.5*(a-b)


def thumbnail(x, gain):
    if x.shape[1]>480:
        x=cv2.resize(x,(480,round(x.shape[0]*480/x.shape[1])),interpolation=cv2.INTER_AREA)
    return preview(x,gain)


def measure(root, case, gain, crop=None):
    folder = root/case
    meta = read_meta(folder)
    validate(meta,read_meta(root/'refA'),read_meta(root/'refB'))
    shape=(meta['height'],meta['width'],3)
    roi=np.s_[:,:]
    if crop:
        left,top,w,h=crop
        if min(left,top)<0 or min(w,h)<1 or left+w>shape[1] or top+h>shape[0]:
            raise ValueError('Preview crop is outside the image')
        roi=np.s_[top:top+h,left:left+w]
    ids=range(meta['start'],meta['start']+meta['frames'])
    with (folder/'frame_gpu.csv').open() as f:
        timings=list(csv.DictReader(f))
    if [int(r['frame']) for r in timings]!=list(ids):
        raise ValueError('Missing GPU timing')
    result=dict(frames=[],residuals=[])
    refs=[]
    last=None
    values=[]
    for i in ids:
        name=f'frame_{i:06}.exr'
        x,a,b=(image(root/k/'raw'/name,shape) for k in (case,'refA','refB'))
        diff,noise=errors(x,a,b)
        refs.append(thumbnail(.5*(a[roi]+b[roi]),gain))
        result['frames'].append(thumbnail(x[roi],gain))
        result['residuals'].append(thumbnail(abs(diff[roi]),gain*4))
        del x,a,b
        row=dict(frame=i,mse=mse(diff),refNoise=mse(noise),
                 chroma=mse(diff-diff.mean(axis=2,keepdims=True)))
        if last is not None:
            row.update(temporal=mse(diff-last[0]),temporalNoise=mse(noise-last[1]))
        last=(diff,noise)
        values.append(row)
    def avg(key):
        return float(np.mean([v[key] for v in values if key in v]))
    result['stats']=dict(case=case,spp=meta['samples'],rmse=avg('mse')**.5,
        chroma=avg('chroma')**.5,temporal=avg('temporal')**.5,
        adjustedMse=avg('mse')-avg('refNoise'),
        adjustedTemporalMse=avg('temporal')-avg('temporalNoise'),
        gpuMs=float(np.median([float(t['total_ms']) for t in timings[1:]])))
    return result,refs,values


def csv_write(file,rows):
    with file.open('w',newline='') as f:
        writer=csv.DictWriter(f,fieldnames=list(rows[-1]))
        writer.writeheader()
        writer.writerows(rows)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root',type=Path)
    parser.add_argument('output',type=Path)
    parser.add_argument('--gain',type=float,default=1.)
    parser.add_argument('--crop',type=int,nargs=4,metavar=('X','Y','WIDTH','HEIGHT'),
                        help='Crop display only. Statistics always cover the full image.')
    args=parser.parse_args()
    root=args.root
    args.output.mkdir(parents=True,exist_ok=True)
    data={}
    meta=read_meta(root/'refA')
    for case in ('center','shutter','tz','tzexpected','tzpt','tzpt0','shutter8'):
        if not (root/case).is_dir():
            continue
        result,refs,values=measure(root,case,args.gain,args.crop)
        data[case]=result
        csv_write(args.output/(case+'.csv'),values)
    if not data:
        raise ValueError('No matching trials')
    csv_write(args.output/'comparison.csv',[r['stats'] for r in data.values()])
    for case in [*data,'refA','refB']:
        dest=args.output/'runs'/case
        dest.mkdir(parents=True,exist_ok=True)
        for name in ('run.json','frame_gpu.csv','sequence.json'):
            shutil.copy2(root/case/name,dest/name)
    content=dict(scene=meta['scene']+f" · {meta['width']} × {meta['height']}",
                 samples=meta['samples']*2,frames=meta['frames'],gain=args.gain,
                 reference=refs,cases=data,moving=True,label='露光あり')
    if args.crop:
        x,y,w,h=args.crop
        content['scene']+=f'　部分表示 {w} × {h}　左上 ({x}, {y})'
    html=TEMPLATE.replace('__DATA__',json.dumps(content,ensure_ascii=False).replace('<','\\u003c'))
    (args.output/'index.html').write_text(html,encoding='utf8')


if __name__=='__main__':
    main()
