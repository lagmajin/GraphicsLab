"""Pan a camera across subpixel luminous stripes. Run from the project root."""
import argparse
import json
import os
from pathlib import Path
import subprocess

os.environ["OPENCV_IO_ENABLE_OPENEXR"] = "1"
import cv2
import numpy as np


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("out", type=Path)
    parser.add_argument("--frames", type=int, default=4)
    parser.add_argument("--vulkan", action="store_true")
    args = parser.parse_args()
    if args.frames < 2:
        parser.error("at least two frames required")
    folder = args.out.resolve()
    folder.mkdir(parents=True)
    scene = json.loads(Path("scenes/textured_lights.json").read_text(encoding="utf8"))
    asset = Path("scenes/assets/pattern_panel.gltf").resolve()
    scene["objects"][-1]["asset"] = Path(os.path.relpath(asset, folder)).as_posix()
    scene["materials"]["key"]["emissionMap"] = "stripes.hdr"
    rgb = np.zeros((128,1024,3),np.float32)
    rgb[:,::2] = 1
    if not cv2.imwrite(str(folder/"stripes.hdr"),rgb):
        raise RuntimeError("Could not write test radiance")
    metrics = {}
    for mode in ("nearest","bilinear","trilinear"):
        scene["emissionFilter"] = mode
        series = []
        for i in range(args.frames):
            for key in ("position","target"):
                scene["camera"][key][0] = .006*np.sin(i*1.1)
            source = folder/f"{mode}-{i}.json"
            source.write_text(json.dumps(scene), encoding="utf8")
            dest = source.with_suffix("")
            cmd = ["pwsh","-NoProfile","-File","tools/render_sequence.ps1",
                   "-Scene",str(source),"-StartFrame",str(i),"-Frames","1",
                   "-Width","320","-Height","180","-Samples","4","-Exr",
                   "-FramesOnly","-NoDenoise","-OutDir",str(dest)]
            subprocess.run(cmd + (["-Vulkan"] if args.vulkan else []),check=True)
            frame = cv2.imread(str(next((dest/"raw").glob("*.exr"))),-1)
            series.append(frame[20:34,80:240])
        values = np.stack(series)
        if not np.isfinite(values).all():
            raise ValueError("Non-finite radiance")
        metrics[mode] = dict(mean=float(values.mean()),
                             temporal_mae=float(np.abs(np.diff(values,axis=0)).mean()))
        (folder/"metrics.json").write_text(json.dumps(metrics,indent=2))
    print(metrics)


if __name__ == "__main__":
    main()
