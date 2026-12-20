"""Generate a portable comparison page from check_coat_walk.py outputs."""
import csv
import json
from pathlib import Path

import numpy as np
from sample_coat_walk import ROUGH, MU


def write_report(folder: Path, runs, grid=(ROUGH, MU)):
    rows = list(csv.DictReader((folder/"comparison.csv").open(encoding="utf-8")))
    bins = {model: np.load(folder/(model+".npz"))["bins"][:,:,:,:,1:].tolist()
            for model in ("smith","independent")}
    for name, flux in runs:
        bins[name] = flux[2].reshape(4,4,8,8,3).tolist()
    page = """<!doctype html><html lang="ja"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>塗装の多重散乱検証</title>
<style>
body{max-width:960px;margin:auto;padding:3vw;background:#101723;color:#e3edf7;font:15px/1.6 system-ui}
h1{font-size:26px}small,p{color:#bcc8d6}select{background:#253850;color:white;padding:7px;border:0;border-radius:5px}
label{display:inline-block;margin:6px}table{width:100%;font-variant-numeric:tabular-nums}td,th{border-bottom:1px solid #344258;text-align:right;padding:8px}td:first-child,th:first-child{text-align:left}
section{display:flex;flex-wrap:wrap;gap:25px}article{min-width:225px;flex:1}.grid{display:grid;grid-template-columns:repeat(8,1fr);gap:2px}.grid div{aspect-ratio:1}
strong{color:#7ce5ca}h2{font-size:18px;margin-top:26px}
</style>
<h1>塗装の多重散乱検証</h1>
<p>GGX ・屈折率 1.5 ・下地の反射率 (0.65, 0.35, 0.10)</p>
<label>参照 <select id="model"><option value="smith">Smith 高さ相関あり</option><option value="independent">高さ独立</option></select></label>
<label>粗さ <select id="rough"></select></label>
<label>視線余弦 <select id="mu"></select></label>
<label>色 <select id="channel"><option>R</option><option>G</option><option selected>B</option></select></label>
<p id="note"></p>
<table><thead><tr><th>方式</th><th>表面反射率</th><th>塗装反射率</th><th>差</th><th>方向 TV</th><th>表面方位角 TV</th></tr></thead><tbody id="summary"></tbody></table>
<h2>出射方向の分布</h2>
<label>比較 <select id="mode"></select></label>
<section id="plots"></section>
<p>方向ごとの光量を全反射光量で割った比率。横は方位角の絶対値 0° → 180°、縦は上から下へ出射余弦 0 → 1。左右の図の尺度は共通。差の図では橙が過大、青が過小。各区画にカーソルを合わせると値を表示します。</p>
<small>TV は正規化後の64区画の絶対差の和の半分。表面反射率は黒下地での値。塗装反射率には下地からの戻り光を含みます。表面方位角 TV は黒下地の出射余弦を積算した8区画で比較。azimuth は walkcoat に CoatAzimuth を適用したものです。scatter は roughplastic に CoatScatter を適用したものです。</small>
<script>
const rows=ROWS, bins=BINS, roughness=ROUGHNESS, angles=ANGLES;
const get=id=>document.getElementById(id);
const names=Object.keys(bins).slice(2);
for(const [id,values,initial] of [['rough',roughness,roughness.at(-1)],['mu',angles,angles[0]],['mode',names,names.at(-1)]]){
 for(const v of values)get(id).add(new Option(v,v));get(id).value=initial;
}
function redraw(){
 const model=get('model').value, mode=get('mode').value, i=get('rough').selectedIndex,j=get('mu').selectedIndex,k=get('channel').selectedIndex,c='rgb'[k];
 const matched=rows.filter(r=>r.model===model && +r.roughness===roughness[i] && +r.mu===angles[j]);
 const x=matched[0], fmt=n=>(+n).toFixed(5);
 get('note').innerHTML='参照 '+Number(x.samples).toLocaleString()+' 経路 ・平均微小面衝突 '+(+x.mean_hits).toFixed(2)+' 回 ・塗装反射率の標準誤差 '+fmt(x['se_'+c]);
 const line=a=>'<tr>'+a.map(t=>'<td>'+t+'</td>').join('')+'</tr>';
 get('summary').innerHTML=line(['Random Walk',fmt(x.R),fmt(x['walk_'+c]),'—','—','—'])+matched.map(r=>line([r.shader,fmt(r.gpu_R),fmt(r['gpu_'+c]),fmt(r['gpu_'+c]-r['walk_'+c]),fmt(r['tv_'+c]),fmt(r.phi_tv)])).join('');
 function normalized(name){let v=bins[name][i][j].flat().map(a=>a[k]),s=v.reduce((a,b)=>a+b); return v.map(x=>x/s)}
 const a=normalized(model), b=normalized(mode), diff=b.map((v,i)=>v-a[i]), limit=Math.max(...a,...b);
 function grid(label,arr,m,delta=false){return '<article><h3>'+label+'</h3><div class="grid">'+arr.map(v=>'<div title="'+(100*v).toFixed(4)+'%" style="background:rgba('+(delta?(v<0?'76,156,255':'255,146,57'):'92,230,201')+','+Math.sqrt(Math.abs(v)/m)+')"></div>').join('')+'</div><small>最大濃度 '+(m*100).toFixed(3)+'%</small></article>'}
 get('plots').innerHTML=grid('Random Walk',a,limit)+grid(mode,b,limit)+grid('GPU − 参照',diff,Math.max(...diff.map(Math.abs),1e-12),true)
}
document.querySelectorAll('select').forEach(el=>el.onchange=redraw);redraw()
</script></html>"""
    for tag, data in (("ROWS", rows), ("BINS", bins), ("ROUGHNESS", grid[0]), ("ANGLES", grid[1])):
        page = page.replace(tag, json.dumps(data, allow_nan=False))
    (folder/"comparison.html").write_text(page, encoding="utf-8")
