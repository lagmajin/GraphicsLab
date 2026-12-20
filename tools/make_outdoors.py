"""Build standalone outdoor scenes from pinned KayKit CC0 assets (trimesh, numpy, Pillow)."""
import json
from pathlib import Path
import subprocess
from concurrent.futures import ThreadPoolExecutor
import numpy as np
import trimesh
from outdoor_detail import add_detail

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / "build/kaykit"
OUT = ROOT / "scenes/assets/cc0/outdoors"
CITY = "City-Builder-Bits-1.0/63976910ca04d16f0fc531b9c614244be8128713/addons/kaykit_city_builder_bits/Assets/gltf/"
WOOD = "Medieval-Hexagon-Pack-1.0/84fa4e91af6a88989be7c99e0891cede11f2ca38/addons/kaykit_medieval_hexagon_pack/Assets/gltf/decoration/nature/"


def fetch(name):
    dst = CACHE / name
    if not dst.exists():
        url = "https://raw.githubusercontent.com/KayKit-Game-Assets/KayKit-" + (
            WOOD if name.startswith(("tree_", "hexagons")) else CITY) + name
        data = subprocess.check_output(["curl", "-fsSL", "--retry", "2", url])
        dst.write_bytes(data)


def download():
    CACHE.mkdir(parents=True, exist_ok=True)
    names = ["tree_single_A", "tree_single_B", "building_A", "building_C",
             "building_E", "car_taxi", "streetlight"]
    files = [n + ext for n in names for ext in (".bin", ".gltf")]
    with ThreadPoolExecutor(6) as pool:
        list(pool.map(fetch, files + ["citybits_texture.png", "hexagons_medieval.png"]))
    return names

# Small shared sRGB palette. The last three entries approximate painted metal,
# dark reflective glazing, and chrome. Source models have no interiors.
PALETTE = np.array([
    [23, 27, 32], [78, 86, 93], [143, 148, 152], [219, 213, 193],
    [247, 248, 244], [16, 111, 74], [48, 161, 85], [164, 99, 70],
    [205, 75, 53], [95, 159, 224], [245, 185, 47], [59, 91, 116], [172, 195, 204]
])


def material(rgb, rough=.65, metal=0):
    return dict(albedo=np.round((np.array(rgb)/255)**2.2, 5).tolist(),
                rough=rough, metal=metal, emission=[0, 0, 0], emissionStrength=0)


def model(name):
    parts = []
    for g in trimesh.load_scene(CACHE/(name+'.gltf'), process=False).dump():
        uv = g.visual.uv[g.faces].mean(axis=1)
        rgb = g.visual.material.to_color(uv)[:, :3]
        ids = ((rgb[:, None] - PALETTE)**2).sum(axis=2).argmin(axis=1)
        if name == 'car_taxi':
            # The window band is grey in the source atlas, like the wheel rims.
            ids[(ids == 1) & (g.triangles[:, :, 1].mean(axis=1) > .14)] = 11
        parts.append((g.triangles, ids))
    return np.concatenate([p[0] for p in parts]), np.concatenate([p[1] for p in parts])


def build(name, models):
    scene = json.loads((ROOT/'scenes/sky_lights.json').read_text())
    scene['animation']['duration'] = 1
    scene['camera'].update(fNumber=128, exposureEV100=2.35, velocity=[.75, 0, 0])
    scene['lights'][1]['direction'] = scene['environment']['sunDirection'] = [-.45, .68, -.64]
    scene['lights'][1]['angularRadius'] = .035
    objects = scene['objects'] = []
    mats = scene['materials'] = {}
    groups = {}
    forest = name == 'cc0_forest'
    taxi = name == 'cc0_taxi'

    def place(asset, x, z, scale, angle=0):
        tris, ids = models[asset]
        c, s = np.cos(angle), np.sin(angle)
        pts = tris @ np.array([[c, 0, -s], [0, 1, 0], [s, 0, c]]) * scale
        pts += [x, -pts[:, :, 1].min(), z]
        for i in np.unique(ids):
            groups.setdefault(i, []).append(pts[ids == i])

    mats['ground'] = material([114, 146, 71] if forest else [76, 79, 88], .8 if forest else .31)
    if not forest:
        mats['ground'].update(rough=.58, wetness=.95)
    objects.append(dict(name='ground', type='plane', center=[0, 0, 10],
                        normal=[0, 1, 0], size=[140, 140], material='ground'))
    if forest:
        scene['camera'].update(position=[-.45, 1.45, -5], target=[0, 2, 6], focalLengthMm=27,
                               velocity=[.65, 0, 2])
        rng = np.random.default_rng(81)
        for row in range(8):
            for col in (-2, -1, 1, 2):
                place('tree_single_B' if (row+col) % 4 == 0 else 'tree_single_A',
                      col*3.1 + rng.uniform(-.85, .85), row*3.6-2 + rng.uniform(-1, 1),
                      rng.uniform(4, 7), rng.uniform(0, 6))
        for j in range(13):
            place('tree_single_A', (j-6)*3, 26+rng.uniform(0, 5), rng.uniform(6, 11))
        for side in (-1, 1):
            for j in range(7):
                place('tree_single_A', side*rng.uniform(8, 11), j*4, rng.uniform(5, 9))
        mats['trail'] = material([174, 134, 89])
        objects.append(dict(name='trail', type='box', center=[0, -.045, 8],
                            size=[2.45, .1, 48], material='trail'))
    else:
        if taxi:
            scene['camera'].update(position=[-4.6, 1.7, -5.4], target=[0, .92, 0], focalLengthMm=38)
            place('car_taxi', 0, 0, 4.6, np.pi)
            place('building_E', 0, 13, 6)
            for x in (-5, 5):
                place('tree_single_A', x, 4, 4.5)
        else:
            scene['camera'].update(position=[-1.4, 2.3, -8], target=[.3, 3.2, 11],
                                   velocity=[1, 0, 1.8], focalLengthMm=24)
            for i, asset in enumerate(['A', 'C', 'E', 'A']):
                place('building_'+asset, (-1)**i*10, i//2*11+4, 5, (-1)**i*1.57)
            place('building_C', 0, 28, 6)
            place('car_taxi', 2, 4, 4.4, np.pi)
            for x in (-4, 4):
                for z in (6, 14, 21):
                    place('tree_single_A', x, z, 3.4)
                place('streetlight', x, 1, 5, np.pi if x < 0 else 0)
        mats['stripe'] = material([245, 228, 187])
        for j in range(7):
            objects.append(dict(name=f'stripe{j}', type='box', center=[-2 if taxi else 0, 0, j*5-6],
                                size=[.13, .012, 2.7], material='stripe'))

    for i, chunks in sorted(groups.items()):
        key = f'paint{i}'
        mats[key] = material(PALETTE[i], .16 if i >= 10 else .63, .55 if i >= 10 else 0)
        if i in (5, 6):
            mats[key]['leafTransmission'] = .36
        if i == 10:
            mats[key].update(clearcoat=1, clearcoatRoughness=.095, rough=.32, metal=.28)
        pts = np.concatenate(chunks).reshape(-1, 3)
        mesh = trimesh.Trimesh(pts, np.arange(len(pts)).reshape(-1, 3), process=False)
        files = trimesh.exchange.gltf.export_gltf(mesh.scene(), merge_buffers=True)
        doc = json.loads(files['model.gltf'])
        stem = f'{name}_{i}'
        buf = doc['buffers'][0]
        (OUT/(stem+'.bin')).write_bytes(files[buf['uri']])
        buf['uri'] = stem+'.bin'
        (OUT/(stem+'.gltf')).write_text(json.dumps(doc, indent=2)+'\n')
        objects.append(dict(name=key, type='mesh', asset=f'assets/cc0/outdoors/{stem}.gltf', material=key))
    add_detail(scene, OUT, forest)
    (ROOT/'scenes'/(name+'.json')).write_text(json.dumps(scene, indent=2)+'\n')


if __name__ == '__main__':
    OUT.mkdir(parents=True, exist_ok=True)
    models = {n: model(n) for n in download()}
    for scene in ('cc0_forest', 'cc0_city', 'cc0_taxi'):
        build(scene, models)
