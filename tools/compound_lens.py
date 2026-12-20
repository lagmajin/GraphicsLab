"""Fit a fixed-focus GPU ray model to a synthetic four-surface prescription."""
import argparse
import json
from pathlib import Path
import numpy as np

# Millimetres, sensor to scene. Synthetic RGB indices, not a glass catalogue.
SURFACES = [(0, 135, (1.510,1.514,1.522)), (6,-135,(1,1,1)),
            (9, 135, (1.530,1.536,1.547)), (15,-135,(1,1,1))]
D = 3500.
R = 12.
H = 25.


def dot(x,y):
    return (x*y).sum(axis=-1,keepdims=True)


def unit(x):
    return x/np.sqrt(dot(x,x))


def trace(sensor, slope, gap, band, surfaces=SURFACES, clear=24.):
    """Return scene-side intercept at front vertex plane and outgoing slope."""
    z = np.ones_like(sensor[:,:1])
    o = np.hstack((sensor,-gap*z))
    d = unit(np.hstack((slope,z)))
    index = 1.
    for vertex, radius, indices in surfaces:
        center = np.array([0.,0.,vertex+radius])
        v = o-center
        b = dot(v,d)
        disc = b*b-dot(v,v)+radius**2
        if np.any(disc<=0):
            raise ValueError('Missed spherical interface')
        t = -b-np.sign(radius)*np.sqrt(disc)
        o = o+t*d
        if np.any(t<=0) or np.any(dot(o[:,:2],o[:,:2])>clear**2):
            raise ValueError('Outside clear aperture')
        normal = (o-center)/radius
        cosine = -dot(normal,d)
        eta = index/indices[band]
        index = indices[band]
        k = 1-eta**2*(1-cosine**2)
        if np.any(k<=0) or np.any(cosine<=0):
            raise ValueError('No transmitted ray')
        d = eta*d + (eta*cosine-np.sqrt(k))*normal
    slope = d[:,:2]/d[:,2:]
    return o[:,:2]+(surfaces[-1][0]-o[:,2:])*slope, slope


def reference(p,h,gap,band, surfaces=SURFACES, radius=R, height=H, clear=24.):
    # Invert the ray intercept so every channel samples the same front pupil.
    sensor = -height*h
    slope = (radius*p-sensor)/(gap+surfaces[-1][0]*.8)
    for _ in range(8):
        x,_ = trace(sensor,slope,gap,band,surfaces,clear)
        slope += (radius*p-x)/gap
    x,y = trace(sensor,slope,gap,band,surfaces,clear)
    if np.max(abs(x-radius*p))>1e-5:
        raise ValueError(f'Pupil solve failed {np.max(abs(x-radius*p))}')
    return y


def focus():
    a,b = 45.,85.
    for _ in range(40):
        gap = (a+b)/2
        x,y = trace(np.zeros((1,2)),np.array([[.0001,0]]),gap,1)
        if (x+D*y)[0,0]>0:
            a=gap
        else:
            b=gap
    return gap


def basis(p,h):
    a,b,c = dot(p,p),dot(p,h),dot(h,h)
    return np.stack([v*t for t in (1,a,b,c,a*a,a*b,a*c,b*b,b*c,c*c)
                     for v in (p,h)],axis=-1)


def data(n,seed,gap):
    rng=np.random.default_rng(seed)
    def disk():
        phi=rng.uniform(0,2*np.pi,(n,1))
        return np.sqrt(rng.random((n,1)))*np.hstack((np.cos(phi),np.sin(phi)))
    p,h=disk(),disk()
    y=np.stack([reference(p,h,gap,i) for i in range(3)],axis=-1)
    return basis(p,h), y


def fit(out):
    gap=focus()
    x,y=data(4096,12,gap)
    test,target=data(8192,73,gap)
    report={'gapMm':gap,'surfaces':SURFACES}
    # Independent cubic fits even allow more freedom than the Seidel shader.
    for count in (8,20):
        weights=np.linalg.lstsq(x[:,:,:count].reshape(-1,count),y.reshape(-1,3),rcond=None)[0]
        estimate=test[:,:,:count].astype('f')@weights.astype('f')
        err=np.linalg.norm(estimate-target,axis=1)*1000
        chroma=(estimate-target)[:,:,2]-(estimate-target)[:,:,0]
        report[str(count)]=dict(rmsMilliSlope=float(np.sqrt(np.mean(err**2))),
            p99MilliSlope=float(np.percentile(err,99)),
            rbMilliSlope=float(np.sqrt(np.mean(np.sum(chroma**2,axis=1)))*1000))
    out.mkdir(parents=True,exist_ok=True)
    scene=json.loads(Path('scenes/lens_bokeh.json').read_text(encoding='utf-8-sig'))
    cam=scene['camera']
    cam.pop('move')
    f=H/weights[1,1]
    cam.update(focalLengthMm=f,focusDistance=D/1000,fNumber=f/(2*R),
               lens=dict(compound=weights.tolist(),referenceRadiusMm=R,referenceFieldMm=H,
                         distortion=0,breathing=0,barrelDistanceMm=0,barrelRadiusMm=R))
    (out/'compound.json').write_text(json.dumps(scene,indent=2),encoding='utf8')
    (out/'fit.json').write_text(json.dumps(report,indent=2),encoding='utf8')
    print(report)


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('out',type=Path)
    fit(parser.parse_args().out)
