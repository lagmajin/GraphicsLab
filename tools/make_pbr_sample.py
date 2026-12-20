"""Create a UV test GLB with embedded color, normal and packed ORM images."""
from pathlib import Path
import argparse
import math
import numpy as np
from PIL import Image
import trimesh


def sample(path):
    root = Path(__file__).resolve().parents[1]/'scenes/textures'
    color = Image.open(root/'wood095_color.jpg').convert('RGB')
    normal = Image.open(root/'wood095_normal.jpg').convert('RGB')
    rough = Image.open(root/'wood095_rough.jpg').convert('L')
    w,h = rough.size
    y,x = np.indices((h,w))
    # Alternating inlaid metal bands with polished and satin areas.
    metal = (np.abs((y % 64)-32) < 7)
    occlusion = np.where(np.abs((y % 64)-32)==7, 90, 255)
    orm = Image.fromarray(np.stack([occlusion, np.where(metal, 45, np.asarray(rough)), metal*255], axis=-1).astype('uint8'))
    mat = trimesh.visual.material.PBRMaterial(name='inlay', baseColorTexture=color,
        normalTexture=normal, metallicRoughnessTexture=orm, occlusionTexture=orm,
        metallicFactor=1, roughnessFactor=1)
    verts, uv, faces = [], [], []
    cols, rows = 40, 24
    for j in range(rows+1):
        theta = math.pi*j/rows
        for i in range(cols+1):
            phi = 2*math.pi*i/cols
            verts.append([math.sin(theta)*math.cos(phi),math.cos(theta),math.sin(theta)*math.sin(phi)])
            uv.append([i/cols*2,1-j/rows])
            if j and i:
                k = len(verts)-1
                if j > 1:
                    faces.append([k-cols-2,k-cols-1,k])
                if j < rows:
                    faces.append([k-cols-2,k,k-1])
    ball = trimesh.Trimesh(verts,faces,vertex_normals=verts,process=False,
                           visual=trimesh.visual.TextureVisuals(uv=uv,material=mat))
    path.write_bytes(trimesh.exchange.gltf.export_glb(ball.scene(), include_normals=True))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('path', type=Path)
    sample(parser.parse_args().path)
