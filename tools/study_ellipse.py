"""Reference test for curved refraction and directional minification."""
import argparse
import json
from pathlib import Path
import subprocess

from study_ray_cone import fixture
import cv2
import numpy as np


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("out",type=Path)
    parser.add_argument("--vulkan",action="store_true")
    args = parser.parse_args()
    folder = args.out.resolve()
    folder.mkdir(parents=True)
    scene = fixture(folder)
    # Unit sphere, n=1.5, entrance pupil at z=-3. Paraxial image near z=3.
    scene["objects"] = [dict(name="lens",type="sphere",center=[0,0,0],
                             radius=1,material="glass"),scene["objects"][-1]]
    scene["camera"].update(fNumber=64, focalLengthMm=24)
    p = folder/"front.bin"
    xyz = np.array([[-5,-4,3],[5,-4,3],[5,4,3],[-5,4,3]],"<f4")
    p.write_bytes(xyz.tobytes()+p.read_bytes()[48:])
    meta = folder/"front.gltf"
    gltf = json.loads(meta.read_text())
    gltf["accessors"][0].update(min=xyz.min(0).tolist(),max=xyz.max(0).tolist())
    meta.write_text(json.dumps(gltf))
    # Red resolves focus, green measures fine detail across the short axis.
    y,x = np.mgrid[:512,:2048]
    rgb = np.stack([(x//4)%2,(y//4)%2,x%2],axis=-1).astype(np.float32)
    if not cv2.imwrite(str(folder/"stripes.hdr"),rgb[:,:,::-1]):
        raise RuntimeError("Could not write pattern")
    samples = {}
    for mode in ("circle","ellipse","reference"):
        scene["emissionAnisotropy"] = mode=="ellipse"
        scene["emissionRayCone"] = mode!="reference"
        # Disable primary MIP filtering too for the reference.
        scene["emissionFilter"] = "bilinear" if mode=="reference" else "trilinear"
        source = folder/(mode+".json")
        source.write_text(json.dumps(scene))
        cmd = ["pwsh","-NoProfile","-File","tools/render_sequence.ps1",
               "-Scene",str(source),"-Frames","4","-Samples","128" if mode=="reference" else "8",
               "-Seed","91" if mode=="reference" else "17","-Width","320",
               "-Height","180","-Exr","-NoDenoise","-FramesOnly","-OutDir",str(folder/mode)]
        subprocess.run(cmd + (["-Vulkan"] if args.vulkan else []),check=True)
        samples[mode] = read_frames(folder/mode)
    metrics = compare(samples)
    (folder/"metrics.json").write_text(json.dumps(metrics,indent=2))
    print(metrics)
    for name in ("focus","short_axis"):
        if metrics["ellipse"][name]["mae"] >= .5*metrics["circle"][name]["mae"]:
            raise RuntimeError(f"Insufficient detail in {name}")


def read_frames(folder):
    frames = np.stack([cv2.imread(str(p),-1)[:,:,::-1]
                       for p in sorted((folder/"raw").glob("*.exr"))])
    if len(frames)!=4 or not np.isfinite(frames).all():
        raise ValueError("Invalid EXR sequence")
    return frames


def compare(samples):
    ref = samples["reference"].mean(0)
    metrics = {}
    for mode in ("circle","ellipse"):
        metrics[mode] = {}
        for name,ys,xs,channel in [("focus",slice(66,114),slice(136,184),0),
                                   ("short_axis",slice(40,140),slice(240,286),1),
                                   ("fine_stripes",slice(40,140),slice(240,286),2)]:
            region = samples[mode][:,ys,xs,channel]
            metrics[mode][name] = dict(mean=float(region.mean()),
                mae=float(np.abs(region.mean(0)-ref[ys,xs,channel]).mean()),
                temporal_mae=float(np.abs(np.diff(region,axis=0)).mean()))
    return metrics


if __name__ == "__main__":
    main()
