"""Controlled bright source and black-level targets for the patent lenses."""
from pathlib import Path
import json
import sys


def generate(root):
    scene=json.loads(Path('scenes/lens_bokeh.json').read_text(encoding='utf-8-sig'))
    cam=scene['camera']
    cam.update(focalLengthMm=50,fNumber=2.8,sensorHeightMm=15,focusDistance=4.)
    cam.pop('move')
    scene['materials']['white'].update(emission=[1,.9,.75],emissionStrength=1800)
    scene['materials']['tick']['emissionStrength']=.16
    scene['objects']=[scene['objects'][-1],dict(name='sun',type='sphere',
                      center=[1.05,.39,6],radius=.195,material='white')]
    for i in range(13):
        scene['objects'].append(dict(name=f'bar{i}',type='box',material='tick',
            center=[(i-6)*.132,-.29,4],size=[.014,.045 if i%3 else .095,.01]))
    for name in ('gauss','sonnar'):
        for mode,coat,ghosts,veil in [('direct','bare',False,0),('ghost','bare',True,0),
                                     ('bare','bare',True,.006),('film','single',True,.006),
                                     ('coated','single',False,0)]:
            cam['lens']=dict(prescription=name,coating=coat,ghosts=ghosts,veil=veil)
            if ghosts:
                cam['lens']['straySamples']=4
            (root/f'{name}_{mode}.json').write_text(json.dumps(scene,indent=2),encoding='utf8')


if __name__=='__main__':
    generate(Path(sys.argv[1]))
