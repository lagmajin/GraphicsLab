"""Offline neural radiance cache for diffuse second hits. NumPy training, HLSL inference."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess

os.environ["OPENCV_IO_ENABLE_OPENEXR"] = "1"
os.environ["OPENBLAS_NUM_THREADS"] = "1"
import cv2
import numpy as np


def digest(scene):
    return hashlib.sha256(Path(scene).read_bytes()).hexdigest()


def fit(x, y, steps=1600):
    if len(x) < 512 or not np.isfinite(x).all() or not np.isfinite(y).all():
        raise ValueError("Need at least 512 finite diffuse records")
    rng = np.random.default_rng(501)
    idx = rng.permutation(len(x))
    x, y = x[idx].astype('f'), y[idx].astype('f')
    split = int(.9*len(x))
    mean = x[:split].mean(0)
    scale = np.maximum(.05, x[:split].std(0))
    x = np.clip((x-mean)/scale,-4,4)
    # Limit rare outliers in training only. Measure on the original held-out values.
    cap = np.maximum(.01, np.quantile(y[:split],.995,axis=0)).astype('f')
    targets = np.clip(y[:split]/cap,0,1)
    params = [rng.normal(0,.33,(9,32)).astype('f'), np.zeros(32,'f'),
              rng.normal(0,.04,(32,3)).astype('f'), targets.mean(0)]
    m = [np.zeros_like(a) for a in params]
    v = [np.zeros_like(a) for a in params]
    w,b,u,c = params
    for t in range(1,steps+1):
        batch = rng.integers(split,size=512)
        xx = x[batch]
        h = np.maximum(0, xx@w+b)
        grad = (h@u+c-targets[batch])/len(batch)
        dh = (grad@u.T)*(h>0)
        for i,g in enumerate([xx.T@dh,dh.sum(0),h.T@grad,grad.sum(0)]):
            m[i] = .9*m[i]+.1*g
            v[i] = .999*v[i]+.001*g*g
            params[i] -= .003*(m[i]/(1-.9**t))/(np.sqrt(v[i]/(1-.999**t))+1e-8)
    pred = np.clip(np.maximum(0,x[split:]@w+b)@u+c,0,1)*cap
    return dict(records=len(x), heldoutRmse=float(np.sqrt(np.mean((pred-y[split:])**2))),
                constantRmse=float(np.sqrt(np.mean((targets.mean(0)*cap-y[split:])**2))),
                weights=[a.tolist() for a in (mean,scale,cap,w,b,u,c)])


def generate(scene, data):
    if data["sceneHash"] != digest(scene):
        raise ValueError("Scene JSON differs from the training scene")
    shapes = [(9,),(9,),(3,),(9,32),(32,),(32,3),(3,)]
    if len(data["weights"]) != len(shapes):
        raise ValueError("Invalid cache")
    arrays = []
    for values, shape in zip(data["weights"],shapes):
        a = np.asarray(values,dtype='f')
        if a.shape != shape or not np.isfinite(a).all():
            raise ValueError("Invalid cache weights")
        arrays.append(a)
    mean,scale,cap,w,b,u,c = arrays
    if (scale<=0).any() or (cap<=0).any():
        raise ValueError("Invalid normalization")
    def vec(x):
        return 'float3('+','.join(format(float(t),'.9e') for t in x)+')'
    lines = ['#define NEURAL_CACHE','float3 cachedRadiance(float3 p,float3 n,float3 baseColor) {']
    names = ['p','n','baseColor']
    for j,name in enumerate(names):
        sl = slice(3*j,3*j+3)
        lines.append(f'{name}=clamp(({name}-{vec(mean[sl])})/{vec(scale[sl])},-4,4);')
    lines.append('float3 y='+vec(c)+';')
    for i in range(32):
        sums = ['dot('+s+','+vec(w[3*j:3*j+3,i])+')' for j,s in enumerate(names)]
        lines.append('y+='+vec(u[i])+'*max(0.0,'+format(float(b[i]),'.9e')+'+'+'+'.join(sums)+');')
    lines.append('return saturate(y)*'+vec(cap)+'; }')
    return '\n'.join(lines)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('scene',type=Path)
    p.add_argument('output',type=Path)
    p.add_argument('--emit',action='store_true')
    p.add_argument('--shell',default='pwsh')
    p.add_argument('--frames',type=int,default=8)
    a = p.parse_args()
    if a.emit:
        print(generate(a.scene,json.loads(a.output.read_text())))
        return
    a.output.mkdir(parents=True,exist_ok=False)
    data = []
    for mode in ['Position','Normal','Albedo','Suffix']:
        dest = a.output/mode
        subprocess.run([a.shell,'-NoProfile','-File','tools/render_sequence.ps1','-Scene',str(a.scene),
                        '-Exr','-FramesOnly','-NoDenoise','-NrcTraining',mode,'-Samples','1','-Seed','1021',
                        '-Frames',str(a.frames),'-Width','192','-Height','108','-OutDir',str(dest)],check=True)
        files = sorted((dest/'raw').glob('*.exr'))
        if len(files)!=a.frames:
            raise ValueError("Incomplete training pass")
        data.append(np.concatenate([cv2.imread(str(f),-1).reshape(-1,3)[:,::-1] for f in files]))
    pos,normal,albedo,y = data
    valid = (np.linalg.norm(normal,axis=1)>.9) & (np.linalg.norm(normal,axis=1)<1.1)
    model = fit(np.column_stack((pos,normal,albedo))[valid],y[valid])
    model['sceneHash'] = digest(a.scene)
    (a.output/'cache.json').write_text(json.dumps(model,allow_nan=False))
    print({k:v for k,v in model.items() if k!='weights'})


if __name__ == '__main__':
    main()
