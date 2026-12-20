"""Fetch pinned CC0 geometry and build ShaderLab glTFs. Python 3.9+, curl."""
import hashlib
import json
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1] / "scenes/assets/cc0"
root.mkdir(exist_ok=True, parents=True)
base = "https://dl.polyhaven.org/file/ph-assets/Models/gltf/1k/marble_bust_01/marble_bust_01"


def fetch(name, url, digest):
    path = root / name
    data = path.read_bytes() if path.exists() else subprocess.check_output(
        ["curl", "-fsSL", "--retry", "3", "-A", "ShaderLab/1.0", url])
    if hashlib.sha256(data).hexdigest().upper() != digest:
        raise ValueError(f"Unexpected content: {name}")
    if not path.exists():
        path.write_bytes(data)
    return data


def save(doc, name, buffer):
    for key in ("materials", "images", "textures", "samplers", "extensionsUsed"):
        doc.pop(key, None)
    for mesh in doc["meshes"]:
        for prim in mesh["primitives"]:
            prim.pop("material", None)
    doc["buffers"][0]["uri"] = buffer
    (root / name).write_text(json.dumps(doc, indent=2)+"\n", encoding="utf8")


arch = fetch("arch.glb", "https://raw.githubusercontent.com/Evolis-Work/kenney-castle-kit/"
             "83e2f3c1cb8e88cac430f7098006d8c5ae36f126/Models/GLB%20format/tower-square-arch.glb",
             "90CCB41A792EA3C5B8C98A3F18B710B52EBFDCD1E389024168C5AC6E591DD564")
end = 20 + int.from_bytes(arch[12:16], "little")
doc = json.loads(arch[20:end])
(root / "arch.bin").write_bytes(arch[end+8:end+8+doc["buffers"][0]["byteLength"]])
doc["nodes"] = [dict(mesh=0, translation=[0,0,z], scale=[4,4,4]) for z in (-4,0,4,8)]
doc["scenes"] = [{"nodes": list(range(4))}]
doc["scene"] = 0
save(doc, "gallery.gltf", "arch.bin")
bust = json.loads(fetch("source.gltf", base+"_1k.gltf",
    "B6F192FC01BE4349470B66F6F6948BD37620267BDBC86F4568E4D078F97FF09B"))
fetch("bust.bin", base+".bin", "0BB757C1BD00BFE42005C84E7F76DF98CE04A532E595A2DDDA8A0335CD959E33")
save(bust, "bust.gltf", "bust.bin")

# Reuse the same geometry in the combined, life-size interior study.
bust["nodes"][0].update(translation=[-.51, 1.10667, -2.45], rotation=[0, 1, 0, 0], scale=[2, 2, 2])
save(bust, "portrait.gltf", "bust.bin")
