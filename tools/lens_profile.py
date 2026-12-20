"""Validate a compact photographic lens model and emit numeric shader constants."""
import argparse
import json
import math
from pathlib import Path

# Default, lower and upper bounds. Ray slope coefficients are milliradians
# at the reference pupil radius and reference image height.
PARAMS = {
    'blades': (7,3,24), 'rotationDeg': (0,-360,360),
    'barrelRadiusMm': (17,0.1,500), 'barrelDistanceMm': (19,0,500),
    'referenceRadiusMm': (14,0.1,500), 'referenceFieldMm': (21.63,1,500),
    'spherical': (.7,-30,30), 'coma': (.6,-30,30),
    'astigmatism': (.4,-30,30), 'fieldCurvature': (.5,-30,30),
    'distortion': (.018,-.12,.12), 'axialColor': (.45,-20,20),
    'lateralColor': (.35,-20,20), 'breathing': (1,-2,2)
}
EFFECTS = ('iris','barrel','aberrations','chromatic','breathing')


def compile_profile(camera, effects):
    raw=camera.get('lens',{})
    if not isinstance(raw,dict) or set(raw)-PARAMS.keys()-{'compound','focusPolynomial','prescription','coating','ghosts','veil','straySamples'}:
        raise ValueError('Unknown camera.lens field or malformed profile')
    if 'prescription' not in raw and set(raw)&{'coating','ghosts','veil','straySamples'}:
        raise ValueError('Flare options require a photographic prescription')
    keys=effects.lower().split(',')
    if keys==['all']:
        keys=list(EFFECTS)
    if not set(keys)<=set(EFFECTS):
        raise ValueError('Choose all or comma-separated '+','.join(EFFECTS))
    p={}
    for name,(default,lo,hi) in PARAMS.items():
        value=raw.get(name,default)
        if type(value) not in (int,float) or not math.isfinite(value) or not lo<=value<=hi:
            raise ValueError(f'camera.lens.{name} must be finite in [{lo},{hi}]')
        p[name]=value
    if p['blades']!=int(p['blades']):
        raise ValueError('blades must be an integer')
    if 'breathing' in keys:
        end=camera.get('move',{})
        focal=max(camera['focalLengthMm'],end.get('focalLengthMm',camera['focalLengthMm']))
        focus=min(camera['focusDistance'],end.get('focusDistance',camera['focusDistance']))
        if focus*1000<=max(1,p['breathing'])*focal:
            raise ValueError('Focus distance too short for breathing model')
    defines=['#define LENS_OPTICS']
    for name in keys:
        defines.append('#define LENS_'+name.upper())
    for name,v in p.items():
        defines.append(f'#define OPT_{name} ({float(v):.9e})')
    if 'prescription' in raw:
        if __package__:
            from .photo_lens import DATA, shader, flare_profile
        else:
            from photo_lens import DATA, shader, flare_profile
        name=raw['prescription']
        move=camera.get('move',{})
        if (not isinstance(name,str) or name not in DATA or set(raw)-{'prescription','coating','ghosts','veil','straySamples'} or
            'aberrations' not in keys or camera['focalLengthMm']!=50 or
            not 2<=camera['fNumber']<=8 or min(camera['focusDistance'],move.get('focusDistance',1))<.5
            or set(move)&{'focalLengthMm','fNumber'}):
            raise ValueError('Use gauss or sonnar alone with aberrations, fixed 50 mm, f/2 to f/8 and focus >= 0.5 m')
        defines=['#define LENS_OPTICS']+shader(name)
        if set(raw)&{'coating','ghosts','veil','straySamples'}:
            coat=raw.get('coating','bare')
            ghosts=raw.get('ghosts',False)
            veil=raw.get('veil',0)
            if (coat not in ('bare','single') or type(ghosts) is not bool or
                type(veil) not in (float,int) or not 0<=veil<=.1 or 'chromatic' not in keys):
                raise ValueError('Use chromatic, bare/single coating, boolean ghosts and veil in [0,0.1]')
            samples=raw.get('straySamples',1)
            if type(samples) is not int or not 1<=samples<=16 or ('straySamples' in raw and not (ghosts or veil)):
                raise ValueError('straySamples requires ghosts or veil and an integer from 1 to 16')
            defines.append(f'#define PHOTO_SAMPLES {samples}')
            defines.extend(flare_profile(name,coat,ghosts,veil))
        if 'chromatic' in keys:
            defines.append('#define LENS_CHROMATIC')
        if effects.lower()!='all' and set(keys)-{'aberrations','chromatic'}:
            raise ValueError('Photo lenses use an internal round stop and physical focus projection')
        return dict(effects=[k for k in keys if k in ('aberrations','chromatic')],parameters=raw,defines=defines)
    if 'focusPolynomial' in raw:
        poly=raw['focusPolynomial']
        if ('compound' in raw or not isinstance(poly,list) or len(poly)!=3 or
            any(not isinstance(m,list) or len(m)!=20 or
                any(not isinstance(row,list) or len(row)!=3 or
                    any(type(x) not in (float,int) or not math.isfinite(x) or abs(x)>10
                        for x in row) for row in m) for m in poly)):
            raise ValueError('Expected three 20 by 3 focus matrices')
        move=camera.get('move',{})
        if ('aberrations' not in keys or p['distortion'] or p['breathing'] or
            p['referenceRadiusMm']!=8 or p['referenceFieldMm']!=20 or
            camera['focalLengthMm']!=100 or camera['fNumber']<6.25 or
            set(move) & {'focalLengthMm','fNumber'} or
            min(camera['focusDistance'],move.get('focusDistance',1))<.5):
            raise ValueError('AC254 profile needs aberrations, 100 mm, f/6.25 or slower and focus >= 0.5 m')
        defines.extend(['#define LENS_COMPOUND','#define LENS_FOCUS_POLY'])
        for i,rows in enumerate(zip(*poly)):
            a,b,c=['float3('+','.join(f'{v:.9e}' for v in row)+')' for row in rows]
            defines.append(f'#define OPT_ROW{i} ({a}+focusQ*({b}+focusQ*{c}))')
        p['focusPolynomial']=poly
    if 'compound' in raw:
        matrix=raw['compound']
        if (not isinstance(matrix,list) or len(matrix)!=20 or
            any(not isinstance(row,list) or len(row)!=3 or
                any(type(v) not in (int,float) or not math.isfinite(v) or abs(v)>10
                    for v in row) for row in matrix)):
            raise ValueError('Expected 20 RGB coefficient rows')
        if ('aberrations' not in keys or p['distortion'] or p['breathing'] or
            camera.get('focusDistance')!=3.5 or
            set(camera.get('move',{})) & {'focusDistance','focalLengthMm','fNumber'} or
            camera['focalLengthMm']/(2*camera['fNumber'])>12.00001 or
            p['referenceRadiusMm']!=12 or p['referenceFieldMm']!=25):
            raise ValueError('Compound profile requires fixed calibrated optics and aberrations')
        defines.append('#define LENS_COMPOUND')
        for i,row in enumerate(matrix):
            defines.append(f'#define OPT_ROW{i} float3('+','.join(f'{v:.9e}' for v in row)+')')
        p['compound']=matrix
    return dict(effects=keys,parameters=p,defines=defines)


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('scene',type=Path)
    parser.add_argument('effects')
    args=parser.parse_args()
    print(json.dumps(compile_profile(json.loads(args.scene.read_text(encoding='utf-8-sig'))['camera'],args.effects)))
