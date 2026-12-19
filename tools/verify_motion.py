"""Verify the motion-vector AOV (18) against an analytic reprojection.

Rebuilds the pinhole projection of the current and previous cameras from the
scene JSON, unprojects floor pixels with the current camera, projects them with
the previous camera, and compares the result with the AOV's decoded offset.

The AOV stores R/G = prev - current pixel offset (y down) encoded as
0.5 + 0.5 * offset / resolution and is written through the linear->sRGB
conversion, so the PNG is decoded back to linear first. B = 1 marks points
behind the previous camera.

Run with the bundled venv:
  .\\tools\\mitsuba-venv\\Scripts\\python.exe .\\tools\\verify_motion.py scenes\\motion_test.json captures\\motion_aov18.png
"""
import json
import sys

import mitsuba as mi
import numpy as np

mi.set_variant("scalar_rgb")

BALL = (np.array([0.0, 0.16, 0.10]), 0.06)


def camera_basis(cam):
    pos = np.array(cam["position"], float)
    target = np.array(cam["target"], float)
    up0 = np.array(cam["up"], float)
    fwd = target - pos
    fwd /= np.linalg.norm(fwd)
    right = np.cross(up0, fwd)
    right /= np.linalg.norm(right)
    up = np.cross(fwd, right)
    return pos, fwd, right, up


def ray(cam, px, py, res):
    pos, fwd, right, up = camera_basis(cam)
    ndc = np.array([px / res[0] * 2.0 - 1.0, -(py / res[1] * 2.0 - 1.0)])
    half_h = 0.5 * cam["sensorHeightMm"]
    half_w = half_h * res[0] / res[1]
    local = np.array([ndc[0] * half_w, ndc[1] * half_h, cam["focalLengthMm"]])
    d = fwd * local[2] + right * local[0] + up * local[1]
    return pos, d / np.linalg.norm(d)


def project(cam, p, res):
    pos, fwd, right, up = camera_basis(cam)
    v = p - pos
    z = np.dot(v, fwd)
    if z <= 1e-5:
        return None
    half_h = 0.5 * cam["sensorHeightMm"]
    half_w = half_h * res[0] / res[1]
    ndc_x = np.dot(v, right) / z * cam["focalLengthMm"] / half_w
    ndc_y = np.dot(v, up) / z * cam["focalLengthMm"] / half_h
    return np.array([(ndc_x + 1.0) * 0.5 * res[0], (1.0 - ndc_y) * 0.5 * res[1]])


def srgb_to_linear(x):
    return np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)


def main(scene_path, aov_path):
    scene = json.load(open(scene_path, encoding="utf-8-sig"))
    cam = scene["camera"]
    prev = scene.get("previousCamera") or cam
    prev = {**cam, **prev}

    img = np.array(
        mi.Bitmap(aov_path).convert(mi.Bitmap.PixelFormat.RGB, mi.Struct.Type.Float32),
        dtype=np.float64,
    )[..., :3]
    h, w = img.shape[:2]
    res = np.array([w, h])
    lin = srgb_to_linear(np.clip(img, 0.0, 1.0))

    center, radius = BALL
    errs = []
    exp_mag = []
    disocc_bad = 0
    disocc_total = 0
    for py in range(4, h - 4, 3):
        for px in range(4, w - 4, 3):
            o, d = ray(cam, px + 0.5, py + 0.5, res)
            if d[1] >= -1e-6:
                continue
            t_floor = -o[1] / d[1]
            if t_floor <= 0:
                continue
            oc = o - center
            b = np.dot(oc, d)
            c = np.dot(oc, oc) - radius * radius
            if b * b - c > 0 and -b - np.sqrt(b * b - c) < t_floor:
                continue  # the ball occludes this floor point
            hit = o + d * t_floor
            p = project(prev, hit, res)
            # Disocclusion: the point is missing in the previous frame when it
            # is behind that camera or the ball lies between it and the point.
            prev_pos, _, _, _ = camera_basis(prev)
            blocked = p is None
            measured_b = lin[py, px, 2]
            if p is not None:
                to_hit = hit - prev_pos
                dist = np.linalg.norm(to_hit)
                dirn = to_hit / dist
                oc = prev_pos - center
                bb = np.dot(oc, dirn)
                cc = np.dot(oc, oc) - radius * radius
                if bb * bb - cc > 0 and -bb - np.sqrt(bb * bb - cc) < dist - 0.005:
                    blocked = True
                expected = p - np.array([px + 0.5, py + 0.5])
                measured = (lin[py, px, :2] - 0.5) * 2.0 * res
                if measured_b <= 0.5:  # motion is only defined where visible
                    errs.append(np.abs(expected - measured))
                    exp_mag.append(np.linalg.norm(expected))
            if blocked != (measured_b > 0.5):
                disocc_bad += 1
            disocc_total += 1
    errs = np.array(errs)
    print(f"{aov_path}: {len(errs)} floor pixels checked")
    print(f"  mean |error| = {errs.mean(axis=0)} px")
    print(f"  p99  |error| = {np.percentile(errs, 99, axis=0)} px")
    print(f"  max  |error| = {errs.max(axis=0)} px")
    print(f"  mean |expected offset| = {np.mean(exp_mag):.2f} px")
    print(f"  disocclusion mask mismatches = {disocc_bad} / {disocc_total} pixels")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
