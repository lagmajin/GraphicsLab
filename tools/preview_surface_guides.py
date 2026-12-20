"""Render a matched 1:1 crop comparison from existing HDR sequence files."""
import argparse
import json
from pathlib import Path
import subprocess

from compare_sequences import cv, np, read, sequence
from compare_pixel_budget import metadata
from hdr_sequence import SpatialFilter, preview, temporal


def movie(root, destination, crop, speed):
    meta = metadata(root)
    if not meta.get("oidnGuides") or meta.get("splitDielectric") or meta.get("varianceHistoryGuide") or meta.get("specularMotion"):
        raise ValueError("Use a surface-guide sequence with ordinary or primary motion history")
    frames = range(meta["start"], meta["start"] + meta["frames"])
    inputs = [sequence(root / key) for key in ("raw", "denoised")]
    if any(sorted(files) != list(frames) for files in inputs):
        raise ValueError("Incomplete input or denoised sequence")
    camera = json.loads((root/"scene.json").read_text(encoding="utf-8-sig"))["camera"]
    x, y, w, h = crop or (0, 0, meta["width"], meta["height"])
    if x < 0 or y < 0 or w < 240 or h < 2 or h%2 or x+w > meta["width"] or y+h > meta["height"]:
        raise ValueError("Choose a crop inside the image with even height and width >= 240")
    if not 0 < speed <= 4:
        raise ValueError("Expected speed in (0,4]")
    if destination.exists():
        raise FileExistsError(destination)
    command = ["ffmpeg", "-loglevel", "error", "-n", "-f", "rawvideo", "-pix_fmt", "bgr24",
               "-s", f"{2*w+2}x{h+44}", "-r", str(meta["fps"]*speed), "-i", "-",
               "-c:v", "libx264", "-crf", "13", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(destination)]
    canvas = np.full((h+44, 2*w+2, 3), (31,24,22), np.uint8)
    previous = history = None
    device = json.loads((root/"sequence.json").read_text()).get("oidnDevice", "cpu")
    with SpatialFilter(device if device != "none" else "auto") as engine, subprocess.Popen(command, stdin=subprocess.PIPE) as writer:
        for i in frames:
            current = engine.apply(read(inputs[0][i]))
            history = current if previous is None else temporal(current, previous, history)
            previous = current
            for offset, label, image in [(0, "Color + optical flow", history),
                                         (w+2, "Blend + primary motion" if meta.get("primaryMotion")
                                          else "Blend + optical flow", read(inputs[1][i]))]:
                canvas[44:, offset:offset+w] = preview(image[y:y+h, x:x+w], camera)
                cv.putText(canvas, label, (offset+12, 29), cv.FONT_HERSHEY_SIMPLEX,
                           min(.65, w/490), (241,238,231), 1, cv.LINE_AA)
            writer.stdin.write(canvas.tobytes())
        writer.stdin.close()
        if writer.wait():
            raise RuntimeError("ffmpeg failed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--crop", type=int, nargs=4, metavar=("X", "Y", "W", "H"))
    parser.add_argument("--speed", type=float, default=1.)
    movie(**vars(parser.parse_args()))
