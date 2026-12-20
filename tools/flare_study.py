"""Aggregate static backlight renders in linear RGB, isolating the stray contribution."""
from pathlib import Path
import argparse
import csv
import json
import shutil
from quality_viewer import preview, frames
import cv2
import numpy as np

MODES={'direct':'無コート・直達','ghost':'無コート・ゴースト','bare':'無コート・ゴースト＋散乱',
       'coated':'単層膜・直達','film':'単層膜・ゴースト＋散乱'}
LENSES={'gauss':'ダブルガウス型','sonnar':'ゾナー型'}
PAGE="""<!doctype html><html lang="ja"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>逆光レンズ比較</title><style>
body{background:#0e141a;color:#edf3f7;font:16px system-ui;max-width:1150px;margin:5vh auto;padding:2%}
main{display:flex;gap:18px}article{flex:1;min-width:0}img{width:100%;margin:16px 0}
select{background:#202f3c;color:white;padding:8px;font:inherit;border:1px solid #637b8a;border-radius:6px;max-width:100%}
small,p,label{color:#95ccd0}section{margin-bottom:18px}input{accent-color:#6fc7cd}
@media(max-width:750px){main{display:block}}</style>
<p>SHADERLAB　/　BACKLIGHT</p><h1>逆光で見る反射と散乱</h1>
<section><label><input type="checkbox" id="isolate"> 迷光だけ表示</label>　　
<label><input type="checkbox" id="smooth" checked> 迷光のノイズを軽減</label></section>
<main></main><p>50 mm　 F2.8　 384 × 216　 128 spp × 16 枚の線形平均</p>
<p>表示の露出は左右共通。ノイズ軽減は直達成分を引いた差分だけに σ 1.6 px のガウスフィルタを適用。
数値はフィルタ前の線形輝度で、光源を除いた共通領域の平均。GPU 時間は先頭を除く中央値。</p>
<script>
const data=DATA_HERE, iso=document.querySelector('#isolate'), blurBox=document.querySelector('#smooth');
const draw=['gauss_bare','sonnar_bare'].map(key=>{
 const box=document.createElement('article');box.innerHTML='<select aria-label="描画条件"></select><img alt="逆光比較"><small></small>';
 const menu=box.querySelector('select');
 for(const [k,v] of Object.entries(data))menu.add(new Option(v.name,k));
 menu.value=key;document.querySelector('main').append(box);
 const update=()=>{const v=data[menu.value];
 box.querySelector('img').src='data:image/png;base64,'+v.png[2*iso.checked+Number(blurBox.checked)];
 box.querySelector('small').textContent='迷光 '+v.mean.toFixed(4)+'　 /　'+v.ms.toFixed(1)+' ms'};
 menu.onchange=update;update();return update});
iso.onchange=blurBox.onchange=()=>draw.forEach(f=>f());
</script></html>"""


def build(root,out):
    out.mkdir(parents=True,exist_ok=True)
    all_images={}
    stats={}
    settings={}
    for lens,title in LENSES.items():
        for mode,label in MODES.items():
            key=lens+'_'+mode
            path=root/key
            run=json.loads((path/'run.json').read_text(encoding='utf-8-sig'))
            scene=json.loads((path/'scene.json').read_text(encoding='utf-8-sig'))
            optics=scene['camera'].pop('lens')
            if not stats:
                base=scene
            if (base!=scene or optics['prescription']!=lens or run['samples']!=128 or
                run['frames']!=16 or run['seed']!=0 or run['width']!=384 or run['height']!=216):
                raise ValueError(path)
            with (path/'frame_gpu.csv').open(encoding='utf-8-sig') as f:
                times=[float(x['total_ms']) for x in csv.DictReader(f)]
            images=list(frames(path))
            if len(images)!=16 or len(times)!=16:
                raise ValueError(path)
            all_images[key]=np.mean(images,axis=0)
            settings[key]=optics
            stats[key]=dict(name=title+'　'+label,ms=float(np.median(times[1:])))
            dest=out/key
            dest.mkdir(exist_ok=True)
            for file in ('frame_gpu.csv','scene.json','run.json'):
                shutil.copyfile(path/file,dest/file)
    mask=np.ones((216,384),bool)
    for lens in LENSES:
        mask&=all_images[lens+'_direct'].max(axis=2)<2
    def lum(image):
        return image@np.array([.0722,.7152,.2126])
    for key,image in all_images.items():
        optics=settings[key]
        direct=all_images[optics['prescription']+('_coated' if optics['coating']=='single' else '_direct')]
        base=direct*(1-optics['veil'])
        stray=image-base
        filtered=cv2.GaussianBlur(stray,(0,0),1.6)
        stats[key].update(mean=float(lum(stray)[mask].mean()),peak=float(lum(image).max()))
        print(key,stats[key])
        for file,layer in [('mean',image),('stray',stray)]:
            if not cv2.imwrite(str(out/key/(file+'.exr')),layer.astype('f')):
                raise OSError(file)
        stats[key]['png']=[preview(im,.45) for im in [image,base+filtered,stray,filtered]]
    (out/'index.html').write_text(PAGE.replace('DATA_HERE',json.dumps(stats)),encoding='utf8')
    for item in stats.values():
        del item['png']
    (out/'metrics.json').write_text(json.dumps(stats,indent=2,ensure_ascii=False),encoding='utf8')


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('root',type=Path)
    p.add_argument('out',type=Path)
    args=p.parse_args()
    build(args.root,args.out)
