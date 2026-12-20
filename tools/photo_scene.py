"""Generate matching optical test scenes without touching existing camera settings."""
import json
from pathlib import Path
import math


def write(folder):
    chart=json.loads(Path('scenes/lens_bokeh.json').read_text(encoding='utf-8-sig'))
    cam=chart['camera']
    cam.update(focalLengthMm=50,fNumber=2.8,sensorHeightMm=15,focusDistance=.65)
    for obj in chart['objects']:
        if obj['type']=='sphere':
            obj['center'][:2]=[v*.74 for v in obj['center'][:2]]
            obj['radius']=.029
        elif obj['material']=='tick':
            obj['center'][0]*=.65
    for m in ('white','amber','ice'):
        chart['materials'][m]['emissionStrength']=14
    for mode in ('chart','night'):
        if mode=='night':
            cam.update(fNumber=2,focusDistance=.55)
            cam['move']['focusDistance']=2.8
            chart['objects']=chart['objects'][-1:]
            for i in range(48):
                # A receding coil of glass-like pin lights at multiple depths.
                t=i/47
                z=.62+4*t*t
                a=6*math.pi*t+.4
                x=.22*math.cos(a)*(.42+.58*t)
                y=.103*math.sin(a)
                material=('amber' if i%16<8 else 'ice') if i%4 else 'white'
                chart['objects'].append(dict(name=f'bulb{i}',type='sphere',
                    center=[x*z,y*z,z],radius=z*(.0027+.0018*(i%3)),material=material))
        for key in ('gauss','sonnar'):
            cam['lens']={'prescription':key}
            (folder/f'{mode}_{key}.json').write_text(json.dumps(chart,indent=2),encoding='utf8')


if __name__=='__main__':
    import sys
    write(Path(sys.argv[1]))
