"""Monte Carlo mirror of PSPhoton to check the photon deposit.

STATUS: the inner 0-6 cm profile matches the GPU deposit within 10-15%, but the
rim (6-10 cm) does not: the MC predicts 8-10x the 2-3 cm bin while the deposit
shows ~1x. Disabling the Fresnel roulette in the shader changes neither, so the
branching is ruled out; the cause is still open.

Reproduces the shader's algorithm exactly: photons start on a 1.2 m square
plane 5 m up-sun, directions are sampled from the sun disk, dielectric hits use
Fresnel roulette (reflect with probability F, otherwise refract), up to 10
bounces. Landings on the floor are histogrammed and compared with a
--dumpphotons dump.
"""
import sys

import numpy as np

R = 0.06
C = np.array([0.0, 0.16, 0.10])
IOR = 1.52
N = 4000000
SUN_R = 0.01
EDGES = np.array([0.0, 0.01, 0.02, 0.03, 0.04, 0.05, 0.06, 0.08, 0.10])
rng = np.random.default_rng(7)
NO_FRESNEL = len(sys.argv) > 1 and sys.argv[1] == "nof"
CAP = int(sys.argv[2]) if len(sys.argv) > 2 else 10  # dielectric loop cap (shader default 10)
NO_TIR = len(sys.argv) > 3 and sys.argv[3] == "notir"


def fresnel(cos_i, eta):
    sin_t2 = eta * eta * np.maximum(0.0, 1.0 - cos_i * cos_i)
    tir = sin_t2 >= 1.0
    cos_t = np.sqrt(np.maximum(1.0 - sin_t2, 0.0))
    rs = (eta * cos_i - cos_t) / np.maximum(eta * cos_i + cos_t, 1e-5)
    rp = (cos_i - eta * cos_t) / np.maximum(cos_i + eta * cos_t, 1e-5)
    return np.where(tir, 1.0, 0.5 * (rs * rs + rp * rp))


def refract(d, n, eta):
    ci = -np.sum(d * n, axis=1)
    k = 1.0 - eta * eta * (1.0 - ci * ci)
    ok = k >= 0
    out = eta[:, None] * d + (eta * ci - np.sqrt(np.maximum(k, 0)))[:, None] * n
    return out, ok


# Origin on the 1.2 m square plane 5 m up-sun, sun disk directions.
sun_dir = np.array([0.0, 1.0, 0.0])
t = np.array([1.0, 0.0, 0.0])
b = np.cross(sun_dir, t)
u = rng.random((N, 2))
rad = SUN_R * np.sqrt(u[:, 0])
phi = 2 * np.pi * u[:, 1]
ls = sun_dir * np.cos(SUN_R) + (t * np.cos(phi)[:, None] + b * np.sin(phi)[:, None]) * np.sin(SUN_R)
ls /= np.linalg.norm(ls, axis=1, keepdims=True)
q = rng.random((N, 2)) - 0.5
o = ls * 5.0 + (t * q[:, :1] + b * q[:, 1:]) * 1.2
d = -ls

alive = np.ones(N, bool)
lands = []
for bounce in range(CAP):
    oc = o - C
    bb = np.sum(oc * d, axis=1)
    cc = np.sum(oc * oc, axis=1) - R * R
    disc = bb * bb - cc
    hit = disc > 0
    sq = np.sqrt(np.maximum(disc, 0))
    t0 = -bb - sq
    t1 = -bb + sq
    tt = np.where(t0 > 1e-4, t0, t1)  # nearest positive root (inside -> far root)
    hit &= tt > 1e-4
    # escaped: record floor landing
    esc = alive & ~hit
    down = esc & (d[:, 1] < -1e-6)
    with np.errstate(divide="ignore", invalid="ignore"):
        tf = -o[down, 1] / d[down, 1]
    px = o[down, 0] + tf * d[down, 0] - C[0]
    pz = o[down, 2] + tf * d[down, 2] - C[2]
    lands.append(np.hypot(px, pz))
    alive &= hit
    if not alive.any():
        break
    idx = np.where(alive)[0]
    p = o[idx] + tt[idx, None] * d[idx]
    n = (p - C) / R
    entering = np.sum(d[idx] * n, axis=1) < 0
    nf = np.where(entering[:, None], n, -n)
    eta = np.where(entering, 1.0 / IOR, IOR)
    cos_i = -np.sum(d[idx] * nf, axis=1)
    f = np.zeros(len(idx)) if NO_FRESNEL else fresnel(np.maximum(cos_i, 0), eta)
    wi, ok = refract(d[idx], nf, eta)
    if NO_TIR:
        ok = np.ones_like(ok)
    do_reflect = (rng.random(len(idx)) < f) | ~ok
    wi[do_reflect] = d[idx][do_reflect] - 2 * np.sum(d[idx][do_reflect] * nf[do_reflect], axis=1)[:, None] * nf[do_reflect]
    wi /= np.linalg.norm(wi, axis=1, keepdims=True)
    o[idx] = p + wi * 0.0015
    d[idx] = wi

land = np.concatenate(lands)
counts, _ = np.histogram(land, bins=EDGES)
ref = 2
print("MC mirror of PSPhoton (sun disk, Fresnel roulette, 10 bounces):")
print("  bin (cm)   MC deposit")
for i, (lo, hi) in enumerate(zip(EDGES[:-1], EDGES[1:])):
    print(f"  {lo*100:3.0f}-{hi*100:3.0f}   {counts[i]/counts[ref]:8.3f}")
print(f"  landed {len(land)} of {N} rays")
