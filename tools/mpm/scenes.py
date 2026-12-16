"""Studio experiment definitions. Lengths and velocities use grid cells and frames."""
import argparse
from pathlib import Path
import struct
import re

ROOT = Path(__file__).resolve().parents[2]
SCENES = ('pour', 'column', 'dome', 'jets')
# Internal friction, cohesion (stress units), floor friction.
MATERIALS = {'dry': (0.61, 0., 0.8), 'loose': (0.39, 0., 0.45),
             'angular': (0.78, 0., 0.95), 'damp': (0.68, 0.09, 0.9)}
HEADER = struct.Struct('<I5f')
LIMITS = {'friction': (.2,.9), 'cohesion': (0,.6), 'floor': (0,1.2),
          'gravity': (.008,.03), 'radius': (12,36)}


def clip_name(value):
    if not re.fullmatch('[a-z0-9_-]{1,48}', value):
        raise argparse.ArgumentTypeError('Use 1–48 lowercase letters, digits, _ or -')
    return value


def defaults(material):
    return dict(zip(LIMITS, (*MATERIALS[material], .018, 28.)))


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
    for key, (low, high) in LIMITS.items():
        value = getattr(args, key)
        if value is None:
            continue
        if not low <= value <= high:
            parser.error(f'--{key} must be between {low} and {high}')
        settings[key] = value
    if args.scene != 'dome':
        settings['radius'] = 0.
    name = args.name or ('studio' if (args.scene,args.material) == ('pour','dry')
                         else args.scene+'-'+args.material)
    return args.scene, settings, ROOT/'build'/f'{name}.mpm'
