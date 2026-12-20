"""Compare patent prescriptions with a common camera, pupil and sensor sampling."""
import argparse
import csv
import json
from pathlib import Path
import shutil
import numpy as np
from lens_study import PAGE, frames, preview
from photo_lens import bundle, prescription

LABELS={'gauss':'ダブルガウス型','sonnar':'ゾナー型'}


def spots(out):
    # Common sensor coordinate, relative to each lens's central green ray.
    theta=np.arange(48)*np.pi/24
    pupil=np.vstack([[[0.,0.]],*[r*np.column_stack((np.cos(theta),np.sin(theta)))
                                for r in np.linspace(.1,1.1,11)]])
    svg=['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 680" fill="#dfeefe" font-family="sans-serif">',
         '<rect width="100%" height="100%" fill="#10141a"/>']
    metrics={}
    for row,name in enumerate(LABELS):
        m=prescription(name)[1]
        metrics[name]=dict(focalMm=-1/m[1,0],backMm=-m[1,1]/m[1,0])
        svg.append(f'<text x="10" y="{row*315+38}" font-size="20">{LABELS[name]}</text>')
    for i,h in enumerate([0,8,14]):
        clouds={}
        for name in LABELS:
            rays=[]
            for band in range(3):
                front,slope,w=bundle(name,h,.65,2,pupil,band)
                rays.append((front+650*slope,w))
            origin=rays[1][0][0]
            clouds[name]=[(v[w>0]-origin) for v,w in rays]
            # Area-uniform quadrature for RMS, separate from the display rings.
            phi=np.arange(256)*np.pi/128
            grid=np.outer(1.35*np.sqrt((np.arange(128)+.5)/128),np.exp(1j*phi)).ravel()
            front,slope,w=bundle(name,h,.65,2,np.c_[grid.real,grid.imag])
            v=front+650*slope
            center=np.average(v,axis=0,weights=w)
            metrics[name][str(h)]=dict(centroidMm=center.tolist(),
                rmsMm=float(np.sqrt(np.average(np.sum((v-center)**2,axis=1),weights=w))))
        span=max(abs(v).max() for vs in clouds.values() for v in vs)*1.1
        for row,name in enumerate(LABELS):
            cx=160+i*320
            cy=167+row*315
            svg.append(f'<rect x="{cx-120}" y="{cy-120}" width="240" height="240" fill="#1b2431"/>')
            for v,color in zip(clouds[name],['#ff795b','#6df4aa','#86aaff']):
                for dx,dy in v*120/span:
                    svg.append(f'<circle cx="{cx+dx:.2f}" cy="{cy-dy:.2f}" r="1.6" fill="{color}" opacity=".68"/>')
            svg.append(f'<text x="{cx}" y="{cy+140}" text-anchor="middle">像高 {h} mm ・ 一辺 {2*span:.3f} mm</text>')
    svg.append('<text x="40" y="663">F2 ・ 0.65 m の物体側合焦面 ・ 緑の瞳中心光線を原点に表示 ・ 各列内は同じ縮尺</text></svg>')
    (out/'spots.svg').write_text(''.join(svg),encoding='utf8')
    (out/'measurements.json').write_text(json.dumps(metrics,indent=2),encoding='utf8')


def build(root,out):
    out.mkdir(parents=True,exist_ok=True)
    spots(out)
    for scene in ('chart','night'):
        runs={}
        for name,label in LABELS.items():
            folder=root/scene/name
            cfg=json.loads((folder/'run.json').read_text(encoding='utf-8-sig'))
            source=json.loads((folder/'scene.json').read_text(encoding='utf-8-sig'))
            if source['camera'].pop('lens')['prescription']!=name:
                raise ValueError(folder)
            if not runs:
                ref=cfg
                base=source
            if source!=base or any(cfg[k]!=ref[k] for k in ('width','height','fps','frames','seed','samples','start')):
                raise ValueError('Comparison mismatch')
            with (folder/'frame_gpu.csv').open(encoding='utf-8-sig') as f:
                times=[float(x['total_ms']) for x in csv.DictReader(f)]
            images=[preview(im,1) for im in frames(folder)]
            if len(images)!=len(times) or len(images)!=cfg['frames']:
                raise ValueError(folder)
            dest=out/scene/name
            dest.mkdir(parents=True,exist_ok=True)
            for file in ('frame_gpu.csv','scene.json','sequence.json','run.json'):
                shutil.copyfile(folder/file,dest/file)
            runs[name]=dict(name=label,ms=float(np.median(times[1:])),images=images)
            print(scene,name,runs[name]['ms'])
        cam=base['camera']
        move=cam['move']
        u=np.clip(((np.arange(ref['frames'])+ref['start'])/ref['fps']-move['start'])/move['duration'],0,1)
        u=u*u*(3-2*u)
        focus=1/((1-u)/cam['focusDistance']+u/move['focusDistance'])
        data=dict(runs=runs,n=len(focus),dist=focus.tolist(),title='点光源と目盛り' if scene=='chart' else '光のらせん',
                  info=f"50 mm　 F{cam['fNumber']}　 "+'{width} × {height}　 {samples} spp　 {fps} fps'.format(**ref))
        page=PAGE.replace("['off','all']","['gauss','sonnar']").replace(
            "textContent=(+tick.value+1)", "textContent=data.dist[tick.value].toFixed(2)+' m　'+(+tick.value+1)")
        page=page.replace('<main>', '<a href="index.html">点光源と目盛り</a>　<a href="night.html">光のらせん</a><main style="margin-top:20px">')
        page=page.replace('</html>','<h2>絞りを通った光線の分布</h2><img alt="合焦面の分布" src="spots.svg"></html>')
        (out/('index.html' if scene=='chart' else 'night.html')).write_text(page.replace('DATA_HERE',json.dumps(data)),encoding='utf8')


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root',type=Path)
    parser.add_argument('out',type=Path)
    args=parser.parse_args()
    build(args.root,args.out)
