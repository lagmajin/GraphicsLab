"""Compare equal-mass dry columns saved by slab.py (grid cells, 60 Hz)."""
import argparse
from pathlib import Path

import numpy as np


def measure(points):
    end = points[-1]
    width = np.ptp(np.percentile(end, [1, 99], axis=0), axis=0)
    height = np.percentile(end[:, 1], 99) - 3
    # Aspect angle of the bounding triangle, not a measured repose angle.
    aspect = np.degrees(np.arctan2(2*height, width[0]))
    motion = np.linalg.norm(np.diff(points, axis=0), axis=-1).mean(axis=1)
    return (width[0], width[2] if len(width) == 3 else 0., height, aspect,
            motion.max(), motion[-30:].mean())


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archives', type=Path, nargs='+')
    print('archive,mode,width98,depth98,height99,aspect_deg,peak_step,tail_step')
    for path in parser.parse_args().archives:
        with np.load(path) as cache:
            for mode in ('planar', 'volume'):
                print(path.stem, mode, *('%.6g' % x for x in measure(cache[mode])), sep=',')
