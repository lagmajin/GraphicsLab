"""Collect quality_study runs of one static scene into a portable comparison."""
import argparse
import base64
import csv
import json
from pathlib import Path

from quality_study import frames, report
import cv2
import numpy as np


def preview(image, gain):
    rgb = np.maximum(0,image*gain)
    rgb = rgb/(1+rgb)
    rgb = np.where(rgb<=.0031308,12.92*rgb,1.055*rgb**(1/2.4)-.055)
    ok, buf = cv2.imencode('.png',np.round(255*rgb).astype(np.uint8))
    if not ok:
        raise ValueError('Preview encoding failed')
    return base64.b64encode(buf).decode()


def build(sources, output, gain, label):
    # Later sources supersede old cases, and supply the single reference.
    refdir = sources[-1]/'reference'
    def meta(path):
        return json.loads((path/'run.json').read_text(encoding='utf-8-sig'))
    settings = meta(refdir)
    ref = np.stack(list(frames(refdir)))
    if len(ref)!=settings['frames']:
        raise ValueError(refdir)
    target = ref.mean(axis=0)
    records = {}
    for src in sources:
        with (src/'quality.csv').open() as f:
            for row in csv.DictReader(f):
                case = row['case']
                if not case.replace('+','').replace('-','').isalnum():
                    raise ValueError(case)
                folder = src/case
                conf = meta(folder)
                for key in ('scene','width','height','frames','fps','start'):
                    if settings[key]!=conf[key]:
                        raise ValueError('Incompatible '+key)
                records[case]=folder
    output.mkdir(exist_ok=True,parents=True)
    data = {}
    with (output/'comparison.csv').open('w',newline='') as out:
        writer=None
        for case,folder in records.items():
            stats = report(folder,target)
            if not writer:
                writer=csv.DictWriter(out,fieldnames=list(stats))
                writer.writeheader()
            writer.writerow(stats)
            x = np.stack(list(frames(folder)))
            data[case] = dict(stats=stats, frames=[preview(y,gain) for y in x],
                              avg=preview(x.mean(axis=0),gain))
    meta_view = dict(scene=settings['scene'],samples=settings['samples'],frames=len(ref),
                     label=label,gain=gain,reference=preview(target,gain),cases=data)
    html = TEMPLATE.replace('__DATA__',json.dumps(meta_view,ensure_ascii=False).replace('<','\\u003c'))
    (output/'index.html').write_text(html,encoding='utf8')


TEMPLATE = """<!doctype html><html lang="ja"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>ShaderLab · 画質比較</title>
<style>
body{background:#15191e;color:#e6ebee;font:15px/1.7 system-ui;margin:4vw auto;padding:0 3vw;max-width:1320px}
header{color:#70d9bc;font-weight:bold;letter-spacing:2px}h1{font-size:25px;margin:6px 0 18px}
select,button{color:inherit;background:#252f39;border:1px solid #475361;border-radius:6px;font:inherit;padding:5px 10px}
.controls{display:flex;gap:12px;align-items:center;flex-wrap:wrap;margin-bottom:18px}
main{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(320px,100%),1fr));gap:14px}
img{width:100%;display:block;image-rendering:pixelated;margin:9px 0}
table{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums;white-space:nowrap}
td,th{padding:6px 12px;text-align:right;border-bottom:1px solid #39434b}
td:first-child,th:first-child{text-align:left}tr.on{background:#243b39;color:#8ce6ce}
p,th{color:#a7b9c4;font-size:13px}.scroll{overflow:auto}
</style>
<header>SHADERLAB　/　画質比較</header><h1 id="title"></h1>
<div class="controls"><label>サンプル数 <select id="spp"></select> spp</label>
<button id="play">連続表示</button><input type="range" id="frame" min="0" value="0">
<span id="num"></span><label><input id="avg" type="checkbox">全フレーム平均</label></div>
<main><section><select id="left"></select><img id="a" alt="比較元"></section>
<section><select id="right"></select><img id="b" alt="比較先"></section>
<section><div id="caption"></div><img id="ref" alt="高サンプル参照"></section></main>
<p id="condition"></p><div class="scroll"><table><thead><tr><th>手法</th><th>RGB RMSE</th>
<th>色差成分 RMS</th><th>フレーム差 RMS</th><th>平均像 RMSE</th><th>GPU ms</th></tr></thead>
<tbody id="body"></tbody></table></div>
<p id="notes">比較値はデノイズ前の線形 RGB。色差成分は誤差から RGB 3 成分の平均を引いた値。
フレーム差は固定カメラでの隣接画像差。GPU 時間は先頭を除く中央値。参照は同じレンダラーの有限サンプル推定。
材質や光輸送モデルが異なる場合は、差に見た目の変化も含む。連続表示は毎秒 6 枚。</p>
<script>
const d=__DATA__, el=id=>document.getElementById(id), entries=Object.entries(d.cases);
const image=x=>'data:image/png;base64,'+x;
el('title').textContent=d.scene;
el('caption').textContent='参照　'+d.label+'　'+d.samples+' spp × '+d.frames+' 枚';
el('condition').textContent='表示は全画像共通の倍率 '+d.gain+' で Reinhard 変換後に sRGB 化。拡大は最近傍補間。';
if(d.moving){
 el('spp').parentElement.hidden=true;
 el('avg').nextSibling.textContent='絶対誤差 ×4';
 document.querySelectorAll('th')[3].textContent='誤差のフレーム差 RMS';
 document.querySelectorAll('th')[4].textContent='補正後の時間 MSE';
 el('notes').textContent='center は露光中央固定、shutter は移動露光、tz は移動露光と TemporalZ、tzpt はさらに ReSTIR PT、tzexpected は変異の期待値方式。各時刻で独立な2枚の参照を平均し、線形RGB誤差の時間差を測定。補正後は参照ノイズの推定分を差し引いた二乗値。表示は縮小プレビュー、GPU 時間は先頭を除く中央値。毎秒6枚で再生。';
 if(d.cases.tzpt0)el('notes').textContent+=' tzpt0 は空間近傍の再利用なし。shutter8 は移動露光の 8 spp。';
}else el('ref').src=image(d.reference);
el('frame').max=d.frames-1;
for(const n of new Set(entries.map(([k,r])=>r.stats.spp)))el('spp').add(new Option(n,n));
el('spp').value=entries.some(([k,r])=>r.stats.spp===4)?4:entries[0][1].stats.spp;
let timer;
function show(){
 const idx=+el('frame').value;
 if(d.moving)el('ref').src=image(d.reference[idx]);
 el('num').textContent=(idx+1)+' / '+d.frames;
 for(const [side,id] of [['left','a'],['right','b']]){
 const x=d.cases[el(side).value];
 el(id).src=image(el('avg').checked?(d.moving?x.residuals[idx]:x.avg):x.frames[idx])}
 for(const r of el('body').rows)r.className=[el('left').value,el('right').value].includes(r.dataset.key)?'on':'';
}
function change(){
 const rows=entries.filter(([k,x])=>d.moving||x.stats.spp===+el('spp').value);
 const label=(k,x)=>d.moving?k+' · '+x.stats.spp+' spp':k.split('-')[0];
 for(const side of ['left','right']){
 const sel=el(side), old=sel.value.split('-')[0];sel.replaceChildren();
 for(const [k,x] of rows)sel.add(new Option(label(k,x),k));
 sel.selectedIndex=rows.findIndex(([k])=>k.split('-')[0]===old);
 if(sel.selectedIndex<0)sel.selectedIndex=side==='left'?0:rows.length-1}
 el('body').replaceChildren();
 for(const [k,x] of rows){const r=el('body').insertRow();r.dataset.key=k;r.insertCell().textContent=label(k,x);
 for(const col of ['rmse','chroma','temporal',d.moving?'adjustedTemporalMse':'averageError','gpuMs'])r.insertCell().textContent=x.stats[col].toFixed(4)}
 show();
}
el('spp').onchange=change;
for(const id of ['frame','avg','left','right'])el(id).oninput=show;
el('play').onclick=()=>{if(timer){clearInterval(timer);timer=null;el('play').textContent='連続表示'}
else{el('avg').checked=false;el('play').textContent='停止';timer=setInterval(()=>{el('frame').value=(+el('frame').value+1)%d.frames;show()},1000/6)}};
change();
</script></html>"""


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('output',type=Path)
    p.add_argument('sources',nargs='+',type=Path)
    p.add_argument('--gain',type=float,default=1.)
    p.add_argument('--label',required=True)
    a = p.parse_args()
    build(a.sources,a.output,a.gain,a.label)
