"""Compare the caustic AOV (1) with an analytic ray bundle.

For a glass sphere over a floor lit by a sun, traces a dense bundle of
parallel rays through the sphere, bins the landing irradiance in world-radius
annuli, and does the same binning on the AOV image (each pixel unprojected to
the floor). Both profiles are normalized to the 2-3 cm annulus so their shapes
can be compared; as the photon grid gets finer the measured 0-1 cm value should
approach the analytic one.

Run with the bundled venv:
  .\\tools\\mitsuba-venv\\Scripts\\python.exe .\\tools\\caustic_profile.py scenes\\caustic_ref.json captures\\aov1.png
"""
import json
import sys

import mitsuba as mi
import numpy as np

mi.set_variant("scalar_rgb")

EDGES = np.array([0.0, 0.01, 0.02, 0.03, 0.04, 0.05, 0.06, 0.08, 0.10])


def refract3(d, nrm, eta):
    if np.dot(d, nrm) > 0:
        nrm = -nrm
    ci = -np.dot(d, nrm)
    k = 1.0 - eta * eta * (1.0 - ci * ci)
    if k < 0:
        return None
    return eta * d + (eta * ci - np.sqrt(k)) * nrm


def batch_refract(d, nrm, eta):
    """Vectorized refraction; returns (directions, ok mask)."""
    flip = np.sum(d * nrm, axis=-1) > 0
    nrm = np.where(flip[..., None], -nrm, nrm)
    ci = -np.sum(d * nrm, axis=-1)
    k = 1.0 - eta * eta * (1.0 - ci * ci)
    ok = k >= 0
    out = eta * d + (eta * ci - np.sqrt(np.maximum(k, 0)))[..., None] * nrm
    return out, ok


def fresnel_dielectric(ci, n_i, n_t):
    """Unpolarized Fresnel reflectance; ci is cos(theta) in the incident medium."""
    eta = n_i / n_t
    ct2 = 1.0 - eta * eta * (1.0 - ci * ci)
    tir = ct2 < 0
    ct = np.sqrt(np.maximum(ct2, 0))
    r_par = (n_t * ci - n_i * ct) / (n_t * ci + n_i * ct + 1e-9)
    r_perp = (n_i * ci - n_t * ct) / (n_i * ci + n_t * ct + 1e-9)
    f = 0.5 * (r_par * r_par + r_perp * r_perp)
    return np.where(tir, 1.0, f)


def analytic_profile(center, radius, ior, floor_y, n_h=600, n_th=180, bounces=8):
    # Area-uniform sampling over the ball's cross-section: r = R*sqrt(u).
    u = np.linspace(1.0 / n_h, 1.0, n_h)
    th = np.linspace(0, 2 * np.pi, n_th, endpoint=False)
    rh = np.sqrt(u)[:, None] * radius
    th = th[None, :]
    rh, th = np.meshgrid(rh, th, indexing="ij")
    o = np.stack([center[0] + rh * np.cos(th), np.full_like(rh, center[1] + 5.0),
                  center[2] + rh * np.sin(th)], axis=-1)
    d0 = np.broadcast_to(np.array([0.0, -1.0, 0.0]), o.shape)
    oc = o - center
    b = np.sum(oc * d0, axis=-1)
    c = np.sum(oc * oc, axis=-1) - radius * radius
    t = -b - np.sqrt(np.maximum(b * b - c, 0))
    p = o + t[..., None] * d0
    n1 = (p - center) / radius
    ci = -np.sum(d0 * n1, axis=-1)
    d, ok = batch_refract(d0, n1, 1.0 / ior)
    w = (1.0 - fresnel_dielectric(ci, 1.0, ior)) * ok
    lands = []
    weights = []
    for _ in range(bounces):
        oc = p - center
        b = np.sum(oc * d, axis=-1)
        c = np.sum(oc * oc, axis=-1) - radius * radius
        t2 = -b + np.sqrt(np.maximum(b * b - c, 0))
        pe = p + t2[..., None] * d
        ne = (pe - center) / radius
        ci = np.sum(d * ne, axis=-1)
        f = fresnel_dielectric(np.maximum(ci, 0), ior, 1.0)
        dt, okt = batch_refract(d, ne, ior)
        land = pe + ((floor_y - pe[..., 1]) / dt[..., 1])[..., None] * dt
        keep = okt & (w > 1e-4)
        lands.append(np.hypot(land[..., 0] - center[0], land[..., 2] - center[2])[keep])
        weights.append((w * (1.0 - f))[keep])
        d = d - 2.0 * ci[..., None] * ne  # reflective branch stays inside
        p = pe
        w = w * f
        if np.max(w) < 1e-4:
            break
    r = np.concatenate(lands)
    wt = np.concatenate(weights)
    counts, _ = np.histogram(r, bins=EDGES, weights=wt)
    area = np.pi * (EDGES[1:] ** 2 - EDGES[:-1] ** 2)
    return counts / area


def camera_basis(cam):
    pos = np.array(cam["position"], float)
    target = np.array(cam["target"], float)
    up0 = np.array(cam["up"], float)
    fwd = target - pos
    fwd /= np.linalg.norm(fwd)
    right = np.cross(up0, fwd)
    right /= np.linalg.norm(right)
    return pos, fwd, right, np.cross(fwd, right)


def measured_profile(path, scene, ball_center, ball_radius):
    cam = scene["camera"]
    pos, fwd, right, up = camera_basis(cam)
    img = np.array(mi.Bitmap(path).convert(mi.Bitmap.PixelFormat.RGB, mi.Struct.Type.Float32), dtype=np.float64)[..., :3]
    x = np.clip(img, 0, 1)
    lin = np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4).mean(axis=2)
    # AOV 1 is stored as Reinhard(e): invert back to e = y / (1 - y).
    lin = lin / np.maximum(1.0 - lin, 1e-4)
    h, w = lin.shape
    half_h = 0.5 * cam["sensorHeightMm"]
    half_w = half_h * w / h
    acc = np.zeros(len(EDGES) - 1)
    cnt = np.zeros(len(EDGES) - 1)
    for py in range(0, h, 2):
        for px in range(0, w, 2):
            ndc = np.array([(px + 0.5) / w * 2 - 1, -((py + 0.5) / h * 2 - 1)])
            local = np.array([ndc[0] * half_w, ndc[1] * half_h, cam["focalLengthMm"]])
            d = fwd * local[2] + right * local[0] + up * local[1]
            d /= np.linalg.norm(d)
            if d[1] >= -1e-6:
                continue
            tf = -pos[1] / d[1]
            oc = pos - ball_center
            b = np.dot(oc, d)
            c = np.dot(oc, oc) - ball_radius ** 2
            if b * b - c > 0 and -b - np.sqrt(b * b - c) < tf:
                continue
            hit = pos + d * tf
            r = np.hypot(hit[0] - ball_center[0], hit[2] - ball_center[2])
            i = np.searchsorted(EDGES, r) - 1
            if 0 <= i < len(acc):
                acc[i] += lin[py, px]
                cnt[i] += 1
    return acc / np.maximum(cnt, 1)


def main(scene_path, aov_path):
    scene = json.load(open(scene_path, encoding="utf-8-sig"))
    ball = next(o for o in scene["objects"] if o["type"] == "sphere")
    center = np.array(ball["center"], float)
    radius = float(ball["radius"])
    ior = float(scene["materials"][ball["material"]].get("ior", 1.5))
    an = analytic_profile(center, radius, ior, 0.0)
    me = measured_profile(aov_path, scene, center, radius)
    ref = 2  # 2-3 cm annulus
    print(f"{aov_path}: world-radius annulus profiles (normalized to 2-3 cm)")
    print("  bin (cm)  analytic   measured   meas/ana")
    for i, (lo, hi) in enumerate(zip(EDGES[:-1], EDGES[1:])):
        print(f"  {lo*100:3.0f}-{hi*100:3.0f}   {an[i]/an[ref]:8.3f}  {me[i]/me[ref]:8.3f}  {me[i]/an[i]*an[ref]/me[ref]:8.3f}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
