"""Compact reproducible glTF and lat-long HDR emitters for ghost tests."""
import json
from pathlib import Path
import sys
import numpy as np
import cv2


def generate(root):
    panel=json.loads(Path('scenes/assets/panel_key.gltf').read_text(encoding='utf-8-sig'))
    vertices=np.array([[1,.32,6],[1.1,.32,6],[1.1,.46,6],[1,.46,6]],dtype='<f4')
    panel['accessors'][0].update(min=vertices.min(0).tolist(),max=vertices.max(0).tolist())
    (root/'panel_key.gltf').write_text(json.dumps(panel),encoding='utf8')
    (root/'panel_key.bin').write_bytes(vertices.tobytes()+np.array([0,2,1,0,3,2],dtype='<u2').tobytes())
    hdr=np.zeros((256,512,3),np.float32)
    hdr[119:121,394:396]=[8000,3600,1100]
    if not cv2.imwrite(str(root/'lamp.hdr'),hdr):
        raise OSError(root)
    for kind in ('mesh','environment','both','moving','blocked','sphere'):
        scene=json.loads(Path('scenes/lens_bokeh.json').read_text(encoding='utf-8-sig'))
        scene['camera'].update(focalLengthMm=50,fNumber=2.8,sensorHeightMm=15,focusDistance=4,
                                lens=dict(prescription='gauss',coating='bare',ghosts=True))
        scene['camera'].pop('move')
        scene['materials']['white'].update(emission=[1,.45,.15],emissionStrength=12000)
        scene['materials']['dark']['emissionStrength']=0
        scene['objects']=[dict(name='below',type='box',material='dark',center=[0,-5,3],size=[1,1,1])]
        if kind!='environment':
            scene['objects'].append(dict(name='panel',type='mesh',asset='panel_key.gltf',material='white'))
        if kind!='mesh':
            scene['environment']['map']='lamp.hdr'
        if kind=='moving':
            scene['camera']['move']=dict(start=.2,duration=.22,rotationDeg=[0,18,0],focusDistance=.65)
        if kind=='blocked':
            scene['objects'].append(dict(name='wall',type='box',center=[0,0,2],size=[10,10,.1],material='dark'))
        if kind=='sphere':
            scene['objects'].append(dict(name='ball',type='sphere',center=[0,-.35,4],radius=.04,material='white'))
        (root/(kind+'.json')).write_text(json.dumps(scene,indent=2),encoding='utf8')


if __name__=='__main__':
    generate(Path(sys.argv[1]))
