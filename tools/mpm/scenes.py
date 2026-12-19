"""Studio experiment definitions. Lengths and velocities use grid cells and frames."""
import argparse
from pathlib import Path
import struct
import re

ROOT = Path(__file__).resolve().parents[2]
SCENES = ('pour', 'column', 'dome', 'jets')
MODELS = ('sand', 'snow')
# Sand: internal friction, cohesion (stress units), floor friction.
SAND_MATERIALS = {'dry': (0.61, 0., 0.8), 'loose': (0.39, 0., 0.45),
                  'angular': (0.78, 0., 0.95), 'damp': (0.68, 0.09, 0.9)}
# Snow: floor friction, mu, lambda, compression limit, tension limit.
SNOW_MATERIALS = {'powder': (0.65, 8., 16., 0.060, 0.020),
                  'packed': (0.85, 12., 24., 0.045, 0.015),
                  'wet': (0.85, 10., 20., 0.050, 0.015)}
MATERIALS = {**SAND_MATERIALS, **SNOW_MATERIALS}
MATERIAL_MODEL = {**{k: 'sand' for k in SAND_MATERIALS},
                  **{k: 'snow' for k in SNOW_MATERIALS}}
HEADER = struct.Struct('<II9f')
LEGACY_HEADER = struct.Struct('<I5f')
LIMITS = {'friction': (.2,.9), 'cohesion': (0,.6), 'floor': (0,1.2),
          'gravity': (.008,.03), 'radius': (12,36),
          'mu': (2,40), 'lambda': (4,80), 'compression': (.005,.08),
          'tension': (.002,.03)}
SAND_KEYS = ('friction', 'cohesion', 'floor', 'gravity', 'radius')
SNOW_KEYS = ('floor', 'gravity', 'radius', 'mu', 'lambda', 'compression', 'tension')


def clip_name(value):
    if not re.fullmatch('[a-z0-9_-]{1,48}', value):
        raise argparse.ArgumentTypeError('Use 1–48 lowercase letters, digits, _ or -')
    return value


def defaults(material):
    model = MATERIAL_MODEL[material]
    settings = {key: 0. for key in LIMITS}
    settings['model'] = model
    if model == 'sand':
        friction, cohesion, floor = SAND_MATERIALS[material]
        settings.update(friction=friction, cohesion=cohesion, floor=floor,
                        gravity=.018, radius=28.)
    else:
        floor, mu, lam, compression, tension = SNOW_MATERIALS[material]
        settings.update(floor=floor, gravity=.018, radius=28., mu=mu,
                        compression=compression, tension=tension)
        settings['lambda'] = lam
    return settings


def options(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--scene', choices=SCENES, default='pour')
    parser.add_argument('--material', choices=MATERIALS, default='dry')
    parser.add_argument('--name', type=clip_name, help='Output stem under build/')
    for key, (low, high) in LIMITS.items():
        parser.add_argument('--'+key, type=float, help=f'{low} to {high}')
    args = parser.parse_args(argv)
    if args.radius is not None and args.scene != 'dome':
        parser.error('--radius requires --scene dome')
    settings = defaults(args.material)
    model = settings['model']
    allowed = SAND_KEYS if model == 'sand' else SNOW_KEYS
    for key, (low, high) in LIMITS.items():
        value = getattr(args, key)
        if value is None:
            continue
        if key not in allowed:
            parser.error(f'--{key} is not used by {model} materials')
        if not low <= value <= high:
            parser.error(f'--{key} must be between {low} and {high}')
        settings[key] = value
    if args.scene != 'dome':
        settings['radius'] = 0.
    name = args.name or ('studio' if (args.scene,args.material) == ('pour','dry')
                         else args.scene+'-'+args.material)
    return args.scene, settings, ROOT/'build'/f'{name}.mpm'
