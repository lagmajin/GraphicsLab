"""Paired render previews and validation data for the AC254 focus sweep."""
from pathlib import Path
import argparse
import csv
import json
import shutil
import numpy as np
from lens_study import PAGE, frames, preview
from focus_spots import plot


def build(root,out):
    out.mkdir(parents=True,exist_ok=True)
    runs={}
    for name in ('validation.json','focus.json','frozen.json'):
        shutil.copyfile(root/name,out/name)
    scene=json.loads((root/'focus.json').read_text(encoding='utf8'))
    camera=scene['camera']
    move=camera['move']
    for key,label in [('frozen','高次収差を固定'),('focus','距離連動'),('fast','距離連動・高速色収差')]:
        folder=root/key
        cfg=json.loads((folder/'run.json').read_text(encoding='utf-8-sig'))
        fields=('width','height','samples','frames','fps','start','seed')
        if not runs:
            ref=cfg
        if any(cfg[k]!=ref[k] for k in fields) or cfg['fastChromatic']!=(key=='fast'):
            raise ValueError(folder)
        with (folder/'frame_gpu.csv').open(encoding='utf-8-sig') as f:
            times=[float(x['total_ms']) for x in csv.DictReader(f)]
        images=[preview(im,1) for im in frames(folder)]
        if len(images)!=cfg['frames'] or len(times)!=len(images):
            raise ValueError(folder)
        dest=out/'runs'/key
        dest.mkdir(parents=True,exist_ok=True)
        for name in ('run.json','frame_gpu.csv','sequence.json'):
            shutil.copyfile(folder/name,dest/name)
        runs[key]=dict(name=label,ms=float(np.median(times[1:])),images=images)
        print(key,runs[key]['ms'])
    t=np.clip(((np.arange(ref['frames'])+ref['start'])/ref['fps']-move['start'])/move['duration'],0,1)
    u=t*t*(3-2*t)
    distances=1/((1-u)/camera['focusDistance']+u/move['focusDistance'])
    data=dict(runs=runs,title='AC254-100-A　ピント送り',n=ref['frames'],dist=distances.tolist(),
              info='公称 100 mm　 F6.25　 {width} × {height}　 {samples} spp　 {fps} fps'.format(**ref))
    page=PAGE.replace("['off','all']","['frozen','focus']").replace(
        "textContent=(+tick.value+1)", "textContent=data.dist[tick.value].toFixed(2)+' m　'+(+tick.value+1)")
    plot(out)
    page=page.replace('</html>','<h2>光線の広がり</h2><img alt="合焦面での光線分布" src="spots.svg"></html>')
    (out/'index.html').write_text(page.replace('DATA_HERE',json.dumps(data)),encoding='utf8')


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root',type=Path)
    parser.add_argument('out',type=Path)
    args=parser.parse_args()
    build(args.root,args.out)
