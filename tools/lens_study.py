"""Build a portable synchronized comparison from benchmark_lens_optics EXRs."""
import argparse
import csv
import json
from pathlib import Path
import shutil
import numpy as np
from quality_viewer import preview
from quality_study import frames

LABELS = dict(off='薄レンズ', iris='六枚絞り', barrel='口径食', aberrations='幾何収差',
              chromatic='色収差', breathing='ブリージング', all='全効果', light='色収差以外', random='全効果・擬似乱数')
PAGE = """<!doctype html><html lang="ja"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Lens study</title><style>
body{background:#10141a;color:#e8edf4;font:16px system-ui;margin:6vh auto;padding:2%;max-width:1280px}
main,section{display:flex;gap:18px;align-items:center}article,input{flex:1;min-width:0}
img{display:block;width:100%;margin:14px 0}button,select{font:inherit;background:#222b34;color:white;
border:1px solid #425061;border-radius:6px;padding:8px}p,small,a{color:#99ced3}input{accent-color:#83dbcc}
section{margin:30px 0} @media(max-width:720px){main{display:block}}
</style><p>SHADERLAB　 /　 CAMERA TEST</p><h1 id="title"></h1><p id="info"></p>
<main></main><section><button id="play">再生</button><input aria-label="フレーム" id="tick" type="range" min="0" value="0"><output></output></section>
<p>表示は Reinhard + sRGB ・ 6 fps でスロー再生 ・ GPU 時間は先頭を除いた中央値</p>
<script>
const data=DATA_HERE, q=s=>document.querySelector(s), tick=q('#tick');
q('#title').textContent=data.title;q('#info').textContent=data.info;tick.max=data.n-1;
const panels=['off','all'].map(key=>{
 const panel=document.createElement('article');
 panel.innerHTML='<select aria-label="レンズ設定"></select> <small></small><img alt="レンダリング結果">';
 const menu=panel.querySelector('select');
 for(const [k,v] of Object.entries(data.runs))menu.add(new Option(v.name,k));
 menu.value=key;menu.onchange=draw;q('main').append(panel);
 return ()=>{const item=data.runs[menu.value];
 panel.querySelector('small').textContent=item.ms.toFixed(1)+' ms';
 panel.querySelector('img').src='data:image/png;base64,'+item.images[tick.value];};
});
function draw(){panels.forEach(f=>f());q('output').textContent=(+tick.value+1)+' / '+data.n}
tick.oninput=draw;draw();let timer;
q('#play').onclick=()=>{if(timer){clearInterval(timer);timer=null}else{
timer=setInterval(()=>{tick.value=(+tick.value+1)%data.n;draw()},1000/6)}
q('#play').textContent=timer?'停止':'再生'};
</script></html>"""


def measurements(image):
    g = np.maximum(image[:, :, 1] - .04, 0)
    def centroid(left):
        weights = g[:88, left:left+94].sum(axis=0)
        return left + np.average(np.arange(94), weights=weights)
    return [g[104:184, :80].sum(), g[104:184, 221:291].sum(),
            centroid(318) - centroid(100)]


def build(root, out):
    out.mkdir(parents=True, exist_ok=True)
    runs, rows = {}, []
    def config(folder):
        return json.loads((folder/'run.json').read_text(encoding='utf-8-sig'))
    ref = config(root/'off')
    chart = ref['scene'] == 'lens_bokeh'
    n = ref['frames']
    for key, label in LABELS.items():
        folder = root/key
        if not folder.exists() and key not in ('off','all'):
            continue
        run = config(folder)
        if any(run[k] != ref[k] for k in ('scene','frames','width','height','fps','samples','seed','start')):
            raise ValueError(folder)
        with (folder/'frame_gpu.csv').open(encoding='utf-8-sig') as f:
            times = [float(x['total_ms']) for x in csv.DictReader(f)]
        if len(times) != n or n < 2:
            raise ValueError(folder)
        images = []
        for i, image in enumerate(frames(folder)):
            images.append(preview(image, 1))
            rows.append([key, i, times[i]] + (measurements(image) if chart else []))
        if len(images) != n:
            raise ValueError(folder)
        runs[key] = dict(name=label, ms=float(np.median(times[1:])), images=images)
        dest = out/'runs'/key
        dest.mkdir(parents=True, exist_ok=True)
        for file in ('frame_gpu.csv','run.json','scene.json','sequence.json'):
            shutil.copyfile(folder/file, dest/file)
        print(key, runs[key]['ms'], rows[-n][3:], rows[-1][3:])
    with (out/'comparison.csv').open('w', newline='') as f:
        writer = csv.writer(f)
        writer.writerow(['mode','frame','gpu_ms'] + (['outer_G','center_G','spacing_px'] if chart else []))
        writer.writerows(rows)
    data = dict(runs=runs, n=n, title='点光源とピント送り' if chart else '移動カメラ',
                info='{scene}　 {width} × {height}　 {samples} spp　 {fps} fps'.format(**ref))
    (out/'index.html').write_text(PAGE.replace('DATA_HERE',json.dumps(data)),encoding='utf8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    parser.add_argument('out', type=Path)
    args = parser.parse_args()
    build(args.root, args.out)
