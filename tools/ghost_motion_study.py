"""Evaluate the ghost-only layer during an emitter/blocker crossing."""
import csv
import json
from pathlib import Path
import argparse
import shutil
import numpy as np
from lens_study import PAGE, frames, preview

LABEL={'sensor':'同一画素の履歴','pair':'反射面ごとの再投影','raw':'履歴なし','reference':'高標本・履歴なし'}


def rms(x):
    return float(np.sqrt(np.mean(x*x)))


def build(root,out):
    out.mkdir(parents=True,exist_ok=True)
    stats={}
    for lens,title in [('gauss','ダブルガウス型'),('sonnar','ゾナー型')]:
        results={}
        runs={}
        images={}
        for mode,label in LABEL.items():
            folder=root/(lens+'_'+mode)
            cfg=json.loads((folder/'run.json').read_text(encoding='utf-8-sig'))
            x=np.stack(list(frames(folder)))
            if x.shape!=(25,108,192,3) or not cfg['forwardGhostOnly'] or cfg['ghostPairMotion']!=(mode=='pair'):
                raise ValueError(folder)
            with (folder/'frame_gpu.csv').open(encoding='utf-8-sig') as f:
                times=[float(r['total_ms']) for r in csv.DictReader(f)]
            dst=out/folder.name
            dst.mkdir(exist_ok=True)
            for name in ('frame_gpu.csv','scene.json','run.json'):
                shutil.copyfile(folder/name,dst/name)
            images[mode]=x
            ms=float(np.median(times[1:]))
            results[mode]=dict(ms=ms,mean=x.mean(axis=(1,2,3)).tolist())
            runs[mode]=dict(name=label,ms=ms,images=[preview(im,.45) for im in x])
        ref=images['reference']
        for mode,x in images.items():
            results[mode].update(rms=rms(x-ref),visibleRms=rms((x-ref)[np.r_[1:9,16:25]]),
                blockedPeak=float(x[11:14].max()),revealRms=rms(x[14:17]-ref[14:17]))
        if np.any(ref[11:14]) or np.any(images['pair'][11:14]):
            raise ValueError('Nonzero fully occluded layer')
        if results['pair']['rms']>=results['sensor']['rms'] or results['pair']['revealRms']>=results['sensor']['revealRms']:
            raise ValueError('No reduction in trail error')
        initial = rms(images['pair'][0]-images['raw'][0]) / max(1e-8,rms(images['raw'][0]))
        print(lens, 'initial relative RMS', initial)
        if initial > 0.001:
            raise ValueError('Initial history mismatch')
        print(lens,{key:(r['ms'],r['rms'],r['visibleRms'],r['revealRms']) for key,r in results.items()})
        stats[lens]=results
        data=dict(runs=runs,n=25,title=title+'　ゴーストの再投影',
                  info='発光球と遮蔽板の交差　・　ゴースト層のみ　・　24 fps　・　12〜14 枚目は完全遮蔽')
        page=PAGE.replace("['off','all']","['sensor','pair']").replace(
            'tick.max=data.n-1;', 'tick.max=data.n-1;tick.value=12;').replace(
            '<main>', '<a href="index.html">ダブルガウス型</a>　<a href="sonnar.html">ゾナー型</a><main style="margin-top:14px">')
        (out/('index.html' if lens=='gauss' else 'sonnar.html')).write_text(
            page.replace('DATA_HERE',json.dumps(data)),encoding='utf8')
    (out/'metrics.json').write_text(json.dumps(stats,indent=2),encoding='utf8')


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root',type=Path)
    parser.add_argument('out',type=Path)
    args=parser.parse_args()
    build(args.root,args.out)
