"""AC254-100-A catalog prescription, reversed for sensor-to-scene tracing."""
import argparse
import json
from pathlib import Path
import numpy as np
if __package__:
    from .compound_lens import trace, reference, basis
else:
    from compound_lens import trace, reference, basis

# Thorlabs ESK50-A catalog p.5. SCHOTT C,d,F indices (656.3,587.6,486.1 nm).
SURFACES = [(0,128.23,(1.66661,1.67270,1.68750)),
            (2.5,45.71,(1.51432,1.51680,1.52238)),
            (6.5,-62.75,(1.,1.,1.))]
R,H = 8.,20.
CLEAR = 11.43


def paraxial():
    # Map height and slope at rear vertex to front vertex, air to air.
    eps=1e-5
    x,d=trace(np.array([[eps,0],[0.,0]]),np.array([[0.,0],[eps,0]]),
              1.,1,SURFACES,CLEAR)
    return np.array([x[:,0],d[:,0]])/eps @ np.array([[1.,-1.],[0.,1.]])


def gap(q):
    # d_out + (q/1000) x_out = 0, q in inverse metres.
    a,b=paraxial()
    u,v=b+q*.001*a
    return -v/u


def data(q,n,seed):
    rng=np.random.default_rng(seed)
    def disk():
        theta=rng.uniform(0,2*np.pi,(n,1))
        return np.sqrt(rng.random((n,1)))*np.hstack((np.cos(theta),np.sin(theta)))
    p,h=disk(),disk()
    g=gap(q)
    rays=np.stack([reference(p,h,g,i,SURFACES,R,H,CLEAR) for i in range(3)],axis=-1)
    return basis(p,h),rays


def model():
    nodes=[]
    for q in (0,1,2):
        x,y=data(q,4096,12)
        nodes.append(np.linalg.lstsq(x.reshape(-1,20),y.reshape(-1,3),rcond=None)[0])
    a,b,c=nodes
    return np.stack([a,2*b-1.5*a-.5*c,.5*(c+a)-b])


def evaluate(m,q):
    return m[0]+q*(m[1]+q*m[2])


def calibrate(out):
    m=model()
    report=dict(eflMm=-1/paraxial()[1,0],bflMm=gap(0),surfaces=SURFACES,validation=[])
    for q in (.125,.25,.5,.75,1.25,1.5,1.75,1.875):
        x,y=data(q,4096,73)
        coeff=evaluate(m.astype('f'),np.float32(q))
        # Match the complete linear map, freezing only nonlinear aberrations.
        frozen=m[0].astype('f')
        frozen[:2]=coeff[:2]
        row=dict(diopters=q,gapMm=gap(q))
        for key,w in [('frozen',frozen),('dynamic',coeff)]:
            err=(x.astype('f')@w-y)*1000
            row[key]=float(np.sqrt(np.mean(np.sum(err**2,axis=1))))
            row[key+'RB']=float(np.sqrt(np.mean(np.sum((err[:,:,0]-err[:,:,2])**2,axis=1))))
        report['validation'].append(row)
    out.mkdir(exist_ok=True,parents=True)
    scene=json.loads(Path('scenes/lens_bokeh.json').read_text(encoding='utf-8-sig'))
    cam=scene['camera']
    cam.update(sensorHeightMm=18,focalLengthMm=100,fNumber=6.25,focusDistance=.5,
               lens=dict(focusPolynomial=m.tolist(),referenceRadiusMm=R,referenceFieldMm=H,
                         distortion=0,breathing=0,barrelDistanceMm=0,barrelRadiusMm=R))
    cam['move']['focusDistance']=8
    for obj in scene['objects']:
        if obj['type']=='sphere':
            obj['center'][:2]=[v*.35 for v in obj['center'][:2]]
            obj['radius']*=1.2
        elif obj['material']=='tick':
            obj['center'][0]*=.4
            obj['size'][1]*=.6
    for name in ('amber','white','ice'):
        scene['materials'][name]['emissionStrength']=12
    (out/'focus.json').write_text(json.dumps(scene,indent=2),encoding='utf8')
    # Control keeps the identical focus and magnification, varying only first-order terms.
    m[1:,2:]=0
    cam['lens']['focusPolynomial']=m.tolist()
    (out/'frozen.json').write_text(json.dumps(scene,indent=2),encoding='utf8')
    (out/'validation.json').write_text(json.dumps(report,indent=2),encoding='utf8')
    print(report)
    return report


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('out',type=Path)
    calibrate(parser.parse_args().out)
