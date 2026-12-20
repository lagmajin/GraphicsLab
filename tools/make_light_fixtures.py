"""Build small, deterministic geometry and radiance fixtures for MIS tests."""
from pathlib import Path
import json
import numpy as np
import cv2

root = Path(__file__).resolve().parents[1] / "scenes"
assets = root / "assets"


def save(path, data):
    path.write_text(json.dumps(data, indent=2)+"\n", encoding="utf8")


def panel(name, center, size):
    x, y, z = center
    a, b = size
    points = np.array([[x-a,y-b,z-b],[x+a,y-b,z-b],[x+a,y+b,z+b],[x-a,y+b,z+b]], "<f4")
    indices = np.array([0,1,2,0,2,3], "<u2")
    (assets / (name+".bin")).write_bytes(points.tobytes()+indices.tobytes())
    save(assets / (name+".gltf"), dict(asset=dict(version="2.0"), scene=0,
        scenes=[dict(nodes=[0])], nodes=[dict(mesh=0)],
        meshes=[dict(primitives=[dict(attributes=dict(POSITION=0),indices=1)])],
        buffers=[dict(uri=name+".bin",byteLength=60)],
        bufferViews=[dict(buffer=0,byteLength=48),dict(buffer=0,byteOffset=48,byteLength=12)],
        accessors=[dict(bufferView=0,componentType=5126,count=4,type="VEC3",
                        min=points.min(0).tolist(),max=points.max(0).tolist()),
                   dict(bufferView=1,componentType=5123,count=6,type="SCALAR")]))


def scene():
    d = json.loads((root/"sphere_lights.json").read_text(encoding="utf-8-sig"))
    d["objects"] = [o for o in d["objects"] if o["name"] not in ("key","fill")]
    return d


d = scene()
for mat, center, size in [("key",[-1.2,1.52,-.45],[.33,.07]),("fill",[1.2,1.52,-.35],[.18,.16])]:
    name = "panel_"+mat
    panel(name,center,size)
    d["objects"].append(dict(name=name,type="mesh",asset="assets/"+name+".gltf",material=mat))
save(root/"mesh_lights.json", d)

# A numerical 2:1 lat-long test field with unequal bright patches.
d = scene()
rgb = np.full((64,128,3), [.04,.055,.09], np.float32)
rgb[12:16,12:19] = [110,75,35]
rgb[20:24,42:53] = [9,19,46]
assert cv2.imwrite(str(assets/"studio_test.hdr"),rgb[:,:,::-1])
d["environment"]["map"] = "assets/studio_test.hdr"
save(root/"environment_lights.json", d)

mixed = json.loads((root/"mesh_lights.json").read_text(encoding="utf8"))
mixed["environment"]["map"] = d["environment"]["map"]
mixed["objects"].append(dict(name="rim", type="sphere", center=[0,1.48,.6], radius=.09, material="key"))
save(root/"mixed_lights.json", mixed)

d = scene()
d["environment"].update(importanceSampling=True, sunDirection=[.25,.4,-.5], sunIntensity=18)
d["lights"].append(dict(type="sun",direction=[.25,.4,-.5],intensity=18,
                        angularRadius=.005,color=[1,.9,.75]))
save(root/"sky_lights.json",d)


# UV calibration panel with alternating warm and cool radiance strips.
name = "pattern_panel"
panel(name, [0,1.45,-.35], [1.24,.14])
uv = np.array([[0,1],[1,1],[1,0],[0,0]], "<f4")
with (assets/(name+".bin")).open("ab") as out:
    uv.tofile(out)
path = assets/(name+".gltf")
mesh = json.loads(path.read_text())
mesh["buffers"][0]["byteLength"] = 92
mesh["bufferViews"].append(dict(buffer=0,byteOffset=60,byteLength=32))
mesh["accessors"].append(dict(bufferView=2,componentType=5126,count=4,type="VEC2"))
mesh["meshes"][0]["primitives"][0]["attributes"]["TEXCOORD_0"] = 2
save(path,mesh)
rgb = np.zeros((16,128,3), np.float32)
rgb[2:14,4:44] = [1,.18,.04]
rgb[2:14,56:72] = [.85,.8,.6]
rgb[2:14,84:124] = [.04,.38,1]
assert cv2.imwrite(str(assets/"emission_test.hdr"),rgb[:,:,::-1])
d = scene()
d["materials"]["key"].update(emission=[1,1,1], emissionStrength=12,
                              emissionMap="assets/emission_test.hdr")
d["objects"].append(dict(name=name,type="mesh",asset="assets/"+name+".gltf",material="key"))
save(root/"textured_lights.json",d)
