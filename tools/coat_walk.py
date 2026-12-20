"""Float64 Smith GGX dielectric microsurface reference, independent of GPU LUTs.

Directions travel along the ray. xy are world tangents, +z points into
the incident medium. Heights are CDF coordinates on the current side.
See Heitz et al. (2016), Dupuy & Benyoub (2023).
"""
from dataclasses import dataclass
import numpy as np


@dataclass
class Paths:
    direction: np.ndarray     # final escape into air
    base_hits: np.ndarray     # throughput is pigment ** base_hits
    first_order: np.ndarray   # collisions before leaving interface for first time
    first_z: np.ndarray       # signed cosine at that first escape (negative into resin)
    collisions: np.ndarray


def unit(v):
    return v / np.linalg.norm(v, axis=1)[:, None]


def visible(view, alpha, rng):
    # Stretch to a hemisphere. The sum of view and a uniformly sampled
    # spherical-cap direction gives a visible normal even below the horizon.
    scale = np.array([alpha, alpha, 1.])
    v = unit(view*scale)
    phi = rng.random(len(v))*2*np.pi
    dz = (1+v[:, 2]) * (1-rng.random(len(v)))
    z = dz-v[:, 2]
    radius = np.sqrt(np.maximum(0, (1-z)*(1+z)))
    m = np.column_stack((v[:, 0]+radius*np.cos(phi), v[:, 1]+radius*np.sin(phi), dz))
    return unit(m*scale)


def next_height(h, z, alpha, rng):
    # Smith free flights in log CDF. Negative z travels deeper. Upward
    # escape has probability h**Lambda(z); Lambda is zero at normal exit.
    slope2 = alpha**2*np.maximum(0, 1-z*z)
    a = np.abs(z)
    root = np.sqrt(a*a+slope2)
    inv = np.where(z>0, 2*a*(root+a)/np.maximum(slope2, 1e-100),
                   -2*a/(root+a))
    return np.log(h) + rng.exponential(size=len(z))*inv


def scatter(ray, normal, eta, u):
    cosine = np.clip(-np.sum(ray*normal, axis=1), 0, 1)
    ct2 = 1-eta**2*(1-cosine**2)
    ct = np.sqrt(np.maximum(0, ct2))
    rs = (eta*cosine-ct)/np.maximum(eta*cosine+ct, 1e-30)
    rp = (cosine-eta*ct)/np.maximum(cosine+eta*ct, 1e-30)
    cross = (ct2>0) & (u>=.5*(rs*rs+rp*rp))
    out = np.where(cross, eta, 1.)[:, None]*ray
    out += np.where(cross, eta*cosine-ct, 2*cosine)[:, None]*normal
    out[cross, 2] *= -1
    return unit(out), cross


def walk(rough, mu, count, rng, *, ior=1.5, independent=False, limit=1024, interface_only=False):
    """Sample the coated BRDF in flux measure, returning full unweighted paths.

    A cosine-diffuse substrate re-enters the interface from the inside.
    Boundaries are lossless. All paths start and end in air, so no residual
    radiance eta factor remains. With interface_only, stop at either first
    exit and use first_z and first_order only. Never silently drop a truncated path.
    """
    if not (0 < rough <= 1 and 0 < mu <= 1 and count > 0 and ior >= 1):
        raise ValueError("Invalid roughness, view cosine, sample count or IOR")
    alpha = max(rough**2, 1.e-4)
    ids = np.arange(count)
    ray = np.tile([-np.sqrt(1-mu*mu), 0., -mu], (count, 1))
    air = np.ones(count, bool)
    h = np.ones(count)
    result = Paths(np.empty_like(ray), np.zeros(count, int), np.zeros(count, int),
                   np.zeros(count), np.zeros(count, int))
    for _ in range(limit):
        log_h = next_height(h, ray[:, 2], alpha, rng)
        escaped = (log_h >= 0) & (ray[:, 2]>0)
        first = escaped & (result.base_hits[ids]==0)
        result.first_z[ids[first]] = np.where(air[first], 1., -1.)*ray[first, 2]
        result.first_order[ids[first]] = result.collisions[ids[first]]
        done = escaped if interface_only else escaped & air
        result.direction[ids[done]] = ray[done]
        if done.all():
            return result
        # A ray leaving the lower side strikes pigment, then starts a
        # new flight from the resin side on the next iteration.
        base = escaped & ~done
        if base.any():
            result.base_hits[ids[base]] += 1
            r, phi = rng.random((2, base.sum()))
            phi *= 2*np.pi
            ray[base] = np.column_stack((np.sqrt(r)*np.cos(phi), np.sqrt(r)*np.sin(phi),
                                         -np.sqrt(1-r)))
            h[base] = 1
        hit = ~escaped
        if hit.any():
            result.collisions[ids[hit]] += 1
            m = visible(-ray[hit], alpha, rng)
            eta = np.where(air[hit], 1/ior, ior)
            ray[hit], cross = scatter(ray[hit], m, eta, rng.random(len(eta)))
            air[hit] ^= cross
            depth = np.where(cross, -np.expm1(log_h[hit]), np.exp(log_h[hit]))
            if independent:
                depth = rng.random(len(eta))
            h[hit] = np.clip(depth, 1e-100, 1.)
        ids, air, h, ray = ids[~done], air[~done], h[~done], ray[~done]
    raise RuntimeError(f"{len(ids)} unfinished paths at step {limit}")
