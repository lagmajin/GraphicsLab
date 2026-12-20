"""Object-plane ray fans from an 80% field point, relative to reference chief."""
import json
from pathlib import Path
import numpy as np
from focus_lens import basis, evaluate, gap, reference, SURFACES, R, H, CLEAR


def plot(folder):
    model=np.array(json.loads((folder/'focus.json').read_text())['camera']['lens']['focusPolynomial'])
    angle=np.arange(48)*np.pi/24
    p=np.vstack([[[0.,0.]],*[r*np.column_stack((np.cos(angle),np.sin(angle)))
                                for r in np.linspace(.125,1,8)]])
    h=np.zeros_like(p)
    h[:,0]=.8
    x=basis(p,h)
    svg=['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1020 720" fill="#dcf0fc" font-family="sans-serif">',
         '<rect width="100%" height="100%" fill="#10141a"/>']
    for i,name in enumerate(['高次収差を固定','距離連動','3面の参照追跡']):
        svg.append(f'<text x="{210+i*320}" y="38" font-size="20" text-anchor="middle">{name}</text>')
    for row,q in enumerate([1.875,.25]):
        ref=reference(p,h,gap(q),1,SURFACES,R,H,CLEAR)
        w=evaluate(model,q)
        fixed=model[0].copy()
        fixed[:2]=w[:2]
        rays=[x@fixed[:,1],x@w[:,1],ref]
        points=[R*p+(ray-ref[0])*1000/q for ray in rays]
        span=max(abs(v).max() for v in points)*1.1
        cy=201+row*318
        for i,v in enumerate(points):
            cx=210+i*320
            svg.append(f'<rect x="{cx-135}" y="{cy-135}" width="270" height="270" fill="#1b2431"/>')
            svg.append(f'<path d="M{cx-135} {cy}h270 M{cx} {cy-135}v270" stroke="#47607a"/>')
            for u,t in v*135/span:
                svg.append(f'<circle cx="{cx+u:.2f}" cy="{cy-t:.2f}" r="1.4" fill="#78dec8"/>')
        svg.append(f'<text x="75" y="{cy+158}">合焦距離 {1/q:.3f} m　各図の一辺 {span*2:.2f} mm</text>')
    svg.append('<text x="75" y="708">像高 16 mm ・ d線 ・ 物体側の合焦面 ・ 原点は参照主光線の交点</text></svg>')
    (folder/'spots.svg').write_text(''.join(svg),encoding='utf8')


if __name__=='__main__':
    import sys
    plot(Path(sys.argv[1]))
