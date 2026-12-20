"""Compare normal derivatives against independent high-sample EXRs."""
import argparse
import json
from pathlib import Path
import subprocess
from study_ray_cone import fixture
import cv2
import numpy as np


def panel(folder, name, xmin, xmax, height):
    template = Path("scenes/assets/pattern_panel.gltf")
    xyz = np.array([[xmin,height,5],[xmax,height,5],[xmax,height,-5],[xmin,height,-5]],"<f4")
    data = json.loads(template.read_text())
    data["accessors"][0].update(min=xyz.min(0).tolist(),max=xyz.max(0).tolist())
    data["buffers"][0]["uri"] = name+".bin"
    (folder/(name+".bin")).write_bytes(xyz.tobytes()+template.with_suffix(".bin").read_bytes()[48:])
    (folder/(name+".gltf")).write_text(json.dumps(data))


def make_scene(folder):
    scene = fixture(folder)
    scene["specularAA"] = False  # isolate ray differentials from material filtering
    scene["camera"].update(position=[0,3,0],target=[0,0,0],up=[0,0,-1],
                           focalLengthMm=30,shutterAngle=0)
    scene["displacedSwells"] = True
    panel(folder,"back",-6,6,4)
    panel(folder,"front",-6,6,-3)
    panel(folder,"foil",-5,0,.5)
    scene["materials"]["mirror"].update(textureMaps="normal",textureScale=2)
    scene["objects"] = [
        dict(name="foil",type="mesh",asset="foil.gltf",material="mirror"),
        dict(name="water",type="ocean",center=[0,0,0],material="glass",
             waveScale=.65,choppiness=.55,waveWarp=.25)] + scene["objects"][-2:]
    scene["textureAtlas"] = ["flat.png","normal.png","flat.png"]
    y,x = np.mgrid[:256,:256]*(2*np.pi/256)
    n = np.stack([.085*np.sin(6*x+2*y),.06*np.cos(3*y),np.ones_like(x)],axis=-1)
    n /= np.linalg.norm(n,axis=-1,keepdims=True)
    y,x = np.mgrid[:512,:1024]
    rgb = np.stack([(x//6)%2,(y//4)%2,((x+y)//12)%2],axis=-1).astype(np.float32)
    for name,data in [("normal.png",np.round(127.5*(1+n)).astype(np.uint8)),
                      ("flat.png",np.full(n.shape,128,np.uint8)),("stripes.hdr",rgb)]:
        if not cv2.imwrite(str(folder/name),data[:,:,::-1]):
            raise RuntimeError(name)
    return scene


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("out",type=Path)
    parser.add_argument("--vulkan",action="store_true")
    args = parser.parse_args()
    folder = args.out.resolve()
    folder.mkdir(parents=True)
    scene = make_scene(folder)
    frames = {}
    for mode in ("derivatives","previous","reference"):
        ref = mode=="reference"
        scene["emissionNormalDerivatives"] = mode=="derivatives"
        scene["emissionFilter"] = "bilinear" if ref else "trilinear"
        source = folder/(mode+".json")
        source.write_text(json.dumps(scene))
        cmd = ["pwsh","-NoProfile","-File","tools/render_sequence.ps1",
               "-Scene",str(source),"-Frames","4","-Samples","128" if ref else "8",
               "-Seed","91" if ref else "17","-Width","240","-Height","136",
               "-Exr","-NoDenoise","-FramesOnly","-OutDir",str(folder/mode)]
        subprocess.run(cmd + (["-Vulkan"] if args.vulkan else []),check=True)
        frames[mode] = np.stack([cv2.imread(str(p),-1)
                                 for p in sorted((folder/mode/"raw").glob("*.exr"))])
        if len(frames[mode])!=4 or not np.isfinite(frames[mode]).all():
            raise ValueError("Invalid EXRs")
    metrics = {}
    for mode in ("previous","derivatives"):
        metrics[mode] = {}
        for name,x in [("water",15),("foil",135)]:
            region = frames[mode][:,18:118,x:x+90]
            error = region-frames["reference"][:,18:118,x:x+90]
            metrics[mode][name] = dict(mean=float(region.mean()),mae=float(np.abs(error).mean()),
                delta_mae=float(np.abs(np.diff(error,axis=0)).mean()))
    (folder/"metrics.json").write_text(json.dumps(metrics,indent=2))
    print(metrics)
    check_metrics(metrics)


def check_metrics(metrics):
    # Acceptance checks only for this controlled pattern and sample budget.
    for target in ("water","foil"):
        old = metrics["previous"][target]
        new = metrics["derivatives"][target]
        if old["mean"] <= 0 or abs(new["mean"]/old["mean"]-1) > .02:
            raise RuntimeError(f"{target}: radiance drift")
        for key in ("mae","delta_mae"):
            if new[key] >= old[key]:
                raise RuntimeError(f"{target}: {key} did not improve")


if __name__ == "__main__":
    main()
