"""Compare RGB and paired sampling against a separate-seed, higher spp run."""
import argparse
import csv
import json
import shutil
from pathlib import Path
from lens_study import PAGE, frames, preview
import numpy as np


def build(root,out):
    out.mkdir(parents=True,exist_ok=True)
    runs={}
    stats={}
    def config(key):
        return json.loads((root/key/'run.json').read_text(encoding='utf-8-sig'))
    ref=config('independent')
    for key,label in [('full','RGB'),('fast','高速'),('budget','高速'),('independent','比較基準')]:
        folder=root/key
        run=config(key)
        if any(run[k]!=ref[k] for k in ('scene','frames','width','height','fps','start','lensModel','pupilQmc')):
            raise ValueError(folder)
        if key!='independent' and run['seed']==ref['seed']:
            raise ValueError('Use an independent reference seed')
        with (folder/'frame_gpu.csv').open(encoding='utf-8-sig') as f:
            times=[float(x['total_ms']) for x in csv.DictReader(f)]
        images=[]
        mse=[]
        for image,target in zip(frames(folder),frames(root/'independent'),strict=True):
            images.append(preview(image,1))
            mse.append(np.mean((image-target)**2,axis=(0,1)))
        if len(times)!=len(images) or len(images)!=ref['frames']:
            raise ValueError(folder)
        ms=float(np.median(times[1:]))
        stats[key]=dict(ms=ms,rmse=float(np.sqrt(np.mean(mse))),
                        rgb=np.sqrt(np.mean(mse,axis=0))[::-1].tolist())
        runs[key]=dict(name=f"{label} {run['samples']} spp",ms=ms,images=images)
        dest=out/'runs'/key
        dest.mkdir(parents=True,exist_ok=True)
        for file in ('run.json','frame_gpu.csv','scene.json','sequence.json'):
            shutil.copyfile(folder/file,dest/file)
    data=dict(runs=runs,n=ref['frames'],title='色収差とサンプル配分',
              info='{scene}　 {width} × {height}　 {fps} fps'.format(**ref))
    page=PAGE.replace("['off','all']","['full','fast']")
    (out/'index.html').write_text(page.replace('DATA_HERE',json.dumps(data)),encoding='utf8')
    (out/'metrics.json').write_text(json.dumps(stats,indent=2),encoding='utf8')
    print(stats)


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root',type=Path)
    parser.add_argument('out',type=Path)
    args=parser.parse_args()
    build(args.root,args.out)
