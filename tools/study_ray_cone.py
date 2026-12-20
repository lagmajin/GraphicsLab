"""Compare temporal stability through a flat mirror and a parallel glass slab."""
import argparse
import json
import os
from pathlib import Path
import subprocess

os.environ["OPENCV_IO_ENABLE_OPENEXR"] = "1"
import cv2
import numpy as np


def fixture(folder):
    scene = json.loads(Path("scenes/textured_lights.json").read_text(encoding="utf8"))
    scene["camera"].update(position=[0,0,-3], target=[0,0,0], fNumber=32)
    scene["materials"]["mirror"] = dict(scene["materials"]["matte"], metal=1,
                                        rough=.04, albedo=[.98]*3)
    scene["materials"]["glass"] = dict(scene["materials"]["matte"], transmission=1,
                                       rough=0, ior=1.5, albedo=[1]*3)
    scene["materials"]["key"]["emissionMap"] = "stripes.hdr"
    scene["objects"] = [
        dict(name=m, type="box", center=[x,0,0], size=[2,3,.24], material=m)
        for x,m in [(-1,"mirror"),(1,"glass")]]
    # Two identical, two-sided panels. Use a shared UV layout and image.
    template = Path("scenes/assets/pattern_panel.gltf")
    for name,z in [("back",-4),("front",2)]:
        mesh = json.loads(template.read_text())
        xyz = np.array([[-5,-3,z],[5,-3,z],[5,3,z],[-5,3,z]],"<f4")
        mesh["accessors"][0].update(min=xyz.min(0).tolist(),max=xyz.max(0).tolist())
        mesh["buffers"][0]["uri"] = name+".bin"
        (folder/(name+".bin")).write_bytes(xyz.tobytes()+template.with_suffix(".bin").read_bytes()[48:])
        (folder/(name+".gltf")).write_text(json.dumps(mesh))
        scene["objects"].append(dict(name=name,type="mesh",asset=name+".gltf",material="key"))
    rgb = np.zeros((128,2048,3),np.float32)
    rgb[:,::2] = 1
    # A broad dark stripe for checking that low-frequency contrast survives.
    rgb[:32] = 0
    if not cv2.imwrite(str(folder/"stripes.hdr"),rgb):
        raise RuntimeError("Could not write stripes")
    return scene


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("out",type=Path)
    parser.add_argument("--vulkan",action="store_true")
    args = parser.parse_args()
    folder = args.out.resolve()
    folder.mkdir(parents=True)
    scene = fixture(folder)
    metrics = {}
    for mode in ("base","cone"):
        scene["emissionRayCone"] = mode=="cone"
        source = folder/(mode+".json")
        source.write_text(json.dumps(scene))
        cmd = ["pwsh","-NoProfile","-File","tools/render_sequence.ps1",
               "-Scene",str(source),"-Frames","8","-Samples","8","-Width","320",
               "-Height","180","-Exr","-NoDenoise","-FramesOnly","-OutDir",str(folder/mode)]
        subprocess.run(cmd + (["-Vulkan"] if args.vulkan else []),check=True)
        frames = np.stack([cv2.imread(str(p),-1) for p in sorted((folder/mode/"raw").glob("*.exr"))])
        if len(frames)!=8 or not np.isfinite(frames).all():
            raise ValueError("Invalid EXR sequence")
        metrics[mode] = {}
        for material,x in [("mirror",45),("glass",195)]:
            roi = frames[:,65:115,x:x+80]
            metrics[mode][material] = dict(mean=float(roi.mean()),
                temporal_mae=float(np.abs(np.diff(roi,axis=0)).mean()))
    (folder/"metrics.json").write_text(json.dumps(metrics,indent=2))
    print(metrics)
    # Fixture-specific guard against a black frame or excessive gain changes.
    for material in ("mirror", "glass"):
        before, after = metrics["base"][material], metrics["cone"][material]
        if not 5 < before["mean"] < 7 or abs(after["mean"]/before["mean"]-1) > .02:
            raise RuntimeError(f"{material}: unexpected radiance")
        if after["temporal_mae"] >= .5*before["temporal_mae"]:
            raise RuntimeError(f"{material}: unstable subpixel stripes")


if __name__ == "__main__":
    main()
