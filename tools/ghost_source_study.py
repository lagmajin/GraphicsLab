"""Linear ghost-only comparison, with source additivity and history checks."""
from pathlib import Path
import argparse
import csv
import json
import shutil
import numpy as np
from lens_study import PAGE, frames, preview

LABELS={'both':'メッシュ＋HDR','mesh':'発光メッシュ','environment':'HDR環境','moving':'カメラ移動'}


def rms(x):
    return float(np.sqrt(np.mean(x*x)))


def build(root,out):
    out.mkdir(parents=True,exist_ok=True)
    stats,runs,means={},{},{}
    for asset in ('lamp.hdr','panel_key.bin','panel_key.gltf'):
        shutil.copyfile(root/asset,out/asset)
    for case in (*LABELS,'blocked','sphere'):
        shutil.copyfile(root/(case+'.json'),out/(case+'.json'))
        for limit in ([0,16] if case in LABELS else [16]):
            key=f'{case}_{limit}'
            folder=root/key
            cfg=json.loads((folder/'run.json').read_text(encoding='utf-8-sig'))
            with (folder/'frame_gpu.csv').open(encoding='utf-8-sig') as f:
                times=[float(row['total_ms']) for row in csv.DictReader(f)]
            x=np.stack(list(frames(folder)))
            if (cfg['ghostTemporal']!=limit or not cfg['forwardGhostOnly'] or
                len(times)!=len(x) or len(x)!=(32 if case in LABELS else 4)):
                raise ValueError(key)
            dest=out/key
            dest.mkdir(exist_ok=True)
            for file in ('run.json','frame_gpu.csv'):
                shutil.copyfile(folder/file,dest/file)
            ms=float(np.median(times[1:]))
            item=stats[key]=dict(ms=ms,mean=float(x.mean()),peak=float(x.max()))
            if case=='blocked':
                if np.any(x):
                    raise ValueError('Ghost through opaque wall')
                continue
            if item['mean']<=0:
                raise ValueError('Empty layer '+key)
            if case=='sphere':
                continue
            runs[key]=dict(ms=ms,name=LABELS[case]+('・履歴あり' if limit else '・履歴なし'),
                           images=[preview(im,.45) for im in x])
            item['flicker']=rms(np.diff(x[16:],axis=0))
            if limit==0:
                current=x
                means[case]=x.mean(axis=(0,1,2))
            else:
                item['resetError']=rms(x[0]-current[0])
                if case=='moving':
                    item['panError']=rms(x[7:10]-current[7:10])
                else:
                    item['meanRatio']=item['mean']/stats[case+'_0']['mean']
                    item['flickerRatio']=item['flicker']/stats[case+'_0']['flicker']
    stats['combinedOverSumBGR']=(means['both']/(means['mesh']+means['environment'])).tolist()
    if max(abs(r-1) for r in stats['combinedOverSumBGR'])>.02:
        raise ValueError('Source contributions are not additive')
    for case in LABELS:
        result=stats[case+'_16']
        if result['resetError']>1e-4:
            raise ValueError('First frame differs after reset')
        if case!='moving' and (result['flickerRatio']>.15 or abs(result['meanRatio']-1)>.02):
            raise ValueError('Static noise or energy regression')
    if stats['moving_16']['panError']>1e-4:
        raise ValueError('History leaked across fast pan')
    (out/'metrics.json').write_text(json.dumps(stats,indent=2),encoding='utf8')
    data=dict(n=32,runs=runs,title='ゴーストの時間方向デノイズ',
              info='ダブルガウス型　50 mm　 F2.8　 256 × 144　 12 光線 / 画素　 24 fps')
    page=PAGE.replace("['off','all']","['both_0','both_16']").replace(
        'tick.max=data.n-1;', 'tick.max=data.n-1;tick.value=23;')
    (out/'index.html').write_text(page.replace('DATA_HERE',json.dumps(data)),encoding='utf8')
    print(stats)


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root',type=Path)
    parser.add_argument('out',type=Path)
    args=parser.parse_args()
    build(args.root,args.out)
