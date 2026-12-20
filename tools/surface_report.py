"""Build a portable comparison slider from exported surface-guide studies."""
import argparse
import base64
import json
from pathlib import Path

from compare_sequences import cv, read, sequence
from hdr_sequence import preview
from compare_pixel_budget import metadata

TITLES = {'cc0_portrait': '彫像のある回廊', 'cc0_gallery': '建築回廊',
          'cc0_bust': '大理石の胸像', 'budget_parallax': '遮蔽と発光面',
          'environment_lights': '環境光'}


def panel(folder):
    doc = json.loads((folder/'analysis/summary.json').read_text())
    run = metadata(folder/'input')
    camera = json.loads((folder/'input/scene.json').read_text(encoding='utf-8-sig'))['camera']
    frames = range(run['start'], run['start']+run['frames'])
    video = {}
    for method in doc['means']:
        files = sequence(folder/'analysis'/method)
        if sorted(files) != list(frames):
            raise ValueError('Missing replay frames. Run the benchmark with -Export.')
        video[method] = []
        for i in frames:
            ok, png = cv.imencode('.png', preview(read(files[i]), camera))
            if not ok:
                raise OSError(files[i])
            video[method].append('data:image/png;base64,'+base64.b64encode(png).decode())
    return dict(title=TITLES.get(folder.name,folder.name), video=video, metrics=doc['means'],
                frames=len(frames), width=run['width'], height=run['height'], samples=doc['samples'],
                fps=run['fps'], seed=run['seed'])


def build(root):
    folders = sorted((f.parent.parent for f in root.glob('*/analysis/summary.json')),
                     key=lambda f: (f.name != 'cc0_portrait', f.name))
    if not folders:
        raise ValueError('No comparisons under study root')
    payload = json.dumps([panel(d) for d in folders], allow_nan=False).replace('<', r'\u003c')
    template = Path(__file__).with_suffix('.html').read_text(encoding='utf8')
    (root/'index.html').write_text(template.replace('/*DATA*/[]', payload), encoding='utf8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    build(parser.parse_args().root)
