"""Small paired 2D/3D column experiment. Uses NumPy only."""
import argparse
import base64
from itertools import product
import json
from pathlib import Path

import numpy as np

from scenes import ROOT, SNOW_MATERIALS, clip_name

DT = .125
GRAVITY = .018
SUBSTEPS = 8
FRAMES = 151
FLOOR = 3

# The slab has unit density and a 16-cell-high column; the 2D snow lab uses
# four unit-mass points per cell and a 64-cell-high column. Scale the elastic
# moduli so the stress-to-weight ratio stays comparable in this smaller scene.
SNOW_STIFFNESS_SCALE = 1 / 8


def column(depth):
    """Depth 0 selects 2D. Extrude identical XY samples for 3D."""
    xy = np.indices((16, 32)).reshape(2, -1).T * .5 + [44.25, 3.25]
    xy += np.random.default_rng(731).uniform(-.18, .18, xy.shape)
    if not depth:
        return xy
    z = 16 + (np.arange(2*depth)+.5)*.5-depth/2
    return np.column_stack((np.repeat(xy, len(z), axis=0), np.tile(z, len(xy))))


def snow_params(preset, scale=SNOW_STIFFNESS_SCALE):
    floor, mu, lam, compression, tension = SNOW_MATERIALS[preset]
    return dict(floor=floor, mu=mu*scale, **{'lambda': lam*scale},
                compression=compression, tension=tension)


def floor_contact(incoming, friction=0.8):
    """For downward contacts share one friction budget across all tangents."""
    tangent = incoming.copy()
    tangent[:, 1] = 0
    speed = np.linalg.norm(tangent, axis=1)
    scale = np.maximum(0, 1 + friction*incoming[:, 1]/np.maximum(speed, 1e-12))
    return tangent*scale[:, None]


class Slab:
    def __init__(self, depth, material='sand', params=None):
        self.x = column(depth)
        n, d = self.x.shape
        self.shape = np.array([96, 32, 32][:d])
        self.offsets = np.array(list(product(range(3), repeat=d)))
        self.strides = np.cumprod([1, *self.shape[:-1]])
        self.v = np.zeros_like(self.x)
        self.C = np.zeros((n, d, d))
        self.B = np.broadcast_to(np.eye(d), self.C.shape).copy()
        self.eye = np.eye(d)
        self.mass = .5**d
        self.grid_mass = 0.
        self.material = material
        self.floor_friction = .8
        if material == 'snow':
            self.params = dict(params or snow_params('powder'))
            self.floor_friction = self.params['floor']
            self.mu = self.params['mu']
            self.lam = self.params['lambda']
            self.compression = self.params['compression']
            self.tension = self.params['tension']

    def stencil(self):
        base = np.floor(self.x-.5).astype(int)
        f = self.x-base
        w = np.stack((.5*(1.5-f)**2, .75-(f-1)**2, .5*(f-.5)**2), axis=1)
        weights = w[:, self.offsets[:, 0], 0]
        for j in range(1, len(self.shape)):
            weights *= w[:, self.offsets[:, j], j]
        nodes = (base @ self.strides)[:, None] + self.offsets @ self.strides
        return nodes, weights, self.offsets-f[:, None, :]

    def snow_stress(self):
        # Fixed corotated snow: polar decomposition of the trial elastic
        # gradient, clamp singular values, then form P F_e^T.
        F = self.eye + DT*self.C
        Ft = F @ self.B
        bad = np.linalg.det(Ft) < 0.05
        if np.any(bad):
            Ft = Ft.copy()
            Ft[bad] = self.eye
        U, s, Vt = np.linalg.svd(Ft)
        sc = np.clip(s, 1.0 - self.compression, 1.0 + self.tension)
        J = np.prod(sc, axis=1)
        p = 2*self.mu*(sc - 1) + self.lam*((J - 1)*J)[:, None]/sc
        self.B = (U * sc[:, None, :]) @ Vt
        return (U * (p*sc)[:, None, :]) @ U.transpose(0, 2, 1)

    def stress(self):
        if self.material == 'snow':
            return self.snow_stress()
        # Elastic logarithmic strain, compression positive. Project the
        # deviatoric stress onto a cohesionless friction cone in 2D or 3D.
        F = self.eye + DT*self.C
        eig, axes = np.linalg.eigh(F @ self.B @ F.transpose(0, 2, 1))
        strain = .5*np.log(np.maximum(eig, 1e-8))
        mean = strain.mean(axis=1, keepdims=True)
        compression = np.clip(-mean, 0, .35)
        pressure = 40*compression
        dev = strain-mean
        tau = 20*np.sqrt(.5*(dev**2).sum(axis=1, keepdims=True))
        dev *= np.minimum(1., .61*pressure/np.maximum(tau, 1e-12))
        transpose = axes.transpose(0, 2, 1)
        self.B = (axes*np.exp(2*(dev-compression))[:, None, :]) @ transpose
        return (axes*(20*dev-pressure)[:, None, :]) @ transpose

    def step(self):
        nodes, weights, delta = self.stencil()
        affine = self.C - 4*DT*self.stress()
        momentum = self.v[:, None, :] + np.einsum('nij,nkj->nki', affine, delta)
        flat = nodes.ravel()
        mass = weights*self.mass
        grid = np.bincount(flat, mass.ravel())
        self.grid_mass = grid.sum()
        active = np.flatnonzero(grid > 1e-12)
        u = np.zeros((len(grid), len(self.shape)))
        for j in range(len(self.shape)):
            total = np.bincount(flat, (momentum[:, :, j]*mass).ravel())
            u[active, j] = total[active]/grid[active]
        velocity = u[active]
        velocity[:, 1] -= DT*GRAVITY
        coords = active[:, None]//self.strides % self.shape
        hit = (coords[:, 1] <= FLOOR) & (velocity[:, 1] < 0)
        velocity[hit] = floor_contact(velocity[hit], self.floor_friction)
        velocity[(coords <= 2) | (coords >= self.shape-3)] = 0
        u[active] = velocity
        samples = u[nodes]*weights[:, :, None]
        self.v = samples.sum(axis=1)
        self.C = 4*np.einsum('nki,nkj->nij', samples, delta)
        self.x = np.clip(self.x+DT*self.v, [2, FLOOR, 2][:len(self.shape)], self.shape-3)
        if not np.isfinite(self.x).all() or not np.isclose(self.grid_mass, len(self.x)*self.mass):
            raise ArithmeticError('Nonfinite state or incomplete mass transfer')


def simulate(depth, frames=FRAMES, material='sand', params=None):
    sim = Slab(depth, material, params)
    history = [sim.x.copy()]
    for _ in range(1, frames):
        for _ in range(SUBSTEPS):
            sim.step()
        history.append(sim.x.copy())
    return np.asarray(history, dtype=np.float32)


def export(path, planar, volume, meta=None):
    def encode(points):
        return base64.b64encode(np.rint(points*512).astype('<u2').tobytes()).decode()
    payload = dict(frames=len(planar), planar=encode(planar), volume=encode(volume),
                   **(meta or {}))
    template = Path(__file__).with_name('slab.html').read_text(encoding='utf8')
    path.write_text(template.replace('__DATA__', json.dumps(payload)), encoding='utf8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--depth', type=int, choices=range(1, 7), default=3)
    parser.add_argument('--material', choices=('sand', 'snow'), default='sand')
    parser.add_argument('--preset', choices=tuple(SNOW_MATERIALS), default='powder')
    parser.add_argument('--name', type=clip_name)
    args = parser.parse_args()
    name = args.name or ('snow-slab' if args.material == 'snow' else 'slab')
    base = ROOT/'build'/name
    base.parent.mkdir(exist_ok=True)
    params = snow_params(args.preset) if args.material == 'snow' else None
    xy, xyz = simulate(0, material=args.material, params=params), \
        simulate(args.depth, material=args.material, params=params)
    np.savez_compressed(base.with_suffix('.npz'), planar=xy, volume=xyz)
    export(base.with_suffix('.html'), xy, xyz,
           dict(material=args.material, preset=args.preset))
    print(base.with_suffix('.html'))
