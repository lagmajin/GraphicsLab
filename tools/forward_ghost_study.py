"""Compare linear EXRs in a common region excluding the source image itself."""
import argparse
import csv
import json
import shutil
from pathlib import Path
import numpy as np
from lens_study import PAGE, frames, preview


def build(root,out):
    out.mkdir(parents=True,exist_ok=True)
    metrics={}
    y,x=np.indices((144,256))
    mask=(x-213)**2+(y-40)**2>12**2
    for lens,title in [('gauss','ダブルガウス型'),('sonnar','ゾナー型')]:
        runs={}
        results={}
        for mode,label in [('backward','センサー側'),('forward','光源側'),('reference','光源側・高標本'),('filtered','光源側・迷光平滑化'),
                           ('direct','直達のみ'),('blocked','遮蔽あり'),('occludedLayer','遮蔽・ゴーストのみ'),('control','遮蔽・直達のみ')]:
            folder=root/(lens+'_'+mode)
            cfg=json.loads((folder/'run.json').read_text(encoding='utf-8-sig'))
            with (folder/'frame_gpu.csv').open(encoding='utf-8-sig') as f:
                timing=np.array([float(r['total_ms']) for r in csv.DictReader(f)])
            images=np.stack(list(frames(folder)))
            if len(images)!=cfg['frames'] or len(timing)!=len(images) or cfg['samples']!=64:
                raise ValueError(folder)
            average=images.mean(axis=0)
            luma=images[:,mask]@np.array([.0722,.7152,.2126])
            ms=float(np.median(timing[len(timing)//2:]))
            results[mode]=dict(ms=ms,mean=float(luma.mean()),
                temporalRms=float(np.sqrt(luma.var(axis=0,ddof=1).mean())),
                forwardRays=cfg['forwardGhostRays'])
            if mode=='occludedLayer':
                results[mode]['maxGhost']=float(np.max(abs(images)))
                if np.any(images):
                    raise ValueError('Unexpected ghost through blocker')
            if mode=='blocked':
                blocked=images
            if mode=='control':
                results[mode]['maxBlockedDiff']=float(np.max(abs(images-blocked)))
            if mode in ('backward','forward','filtered'):
                runs[mode]=dict(name=label,ms=ms,images=[preview(a,.5) for a in images[:12]])
            if mode!='control':
                runs[mode+'Mean']=dict(name=f'{label}・{len(images)}枚平均',ms=ms,images=[preview(average,.5)])
            dest=out/folder.name
            dest.mkdir(exist_ok=True)
            for name in ('run.json','frame_gpu.csv','scene.json'):
                shutil.copyfile(folder/name,dest/name)
        metrics[lens]=results
        print(lens,results)
        data=dict(n=12,runs=runs,title=title+'　小光源のゴースト',
                  info='50 mm　 F2.8　 256 × 144　 64 spp　 連番と線形平均')
        page=PAGE.replace("['off','all']","['backward','filtered']").replace(
            'item.images[tick.value]', 'item.images[tick.value%item.images.length]').replace(
            '先頭を除いた中央値','後半の中央値').replace('<main>',
            '<a href="index.html">ダブルガウス型</a>　<a href="sonnar.html">ゾナー型</a><main style="margin-top:18px">')
        (out/('index.html' if lens=='gauss' else 'sonnar.html')).write_text(
            page.replace('DATA_HERE',json.dumps(data)),encoding='utf8')
    (out/'metrics.json').write_text(json.dumps(metrics,indent=2),encoding='utf8')


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root',type=Path)
    parser.add_argument('out',type=Path)
    args=parser.parse_args()
    build(args.root,args.out)
