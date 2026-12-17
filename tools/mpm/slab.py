"""Small paired 2D/3D dry column experiment. Uses NumPy only."""
import argparse
import base64
from itertools import product
import json
from pathlib import Path

import numpy as np

from scenes import ROOT, clip_name

DT = .125
GRAVITY = .018
SUBSTEPS = 8
FRAMES = 151
FLOOR = 3


def column(depth):
    """Depth 0 selects 2D. Preserve the XY centroid of each extruded stack."""
    centers = np.indices((16, 32)).reshape(2, -1).T * .5 + [44.25, 3.25]
    xy = centers + np.random.default_rng(731).uniform(-.18, .18, centers.shape)
    if not depth:
        return xy
    z = 16 + (np.arange(2*depth)+.5)*.5-depth/2
    # Mirror the offsets about the mid-plane, keeping each column centred.
    # Stay inside the original half-cell strata, including the bottom row.
    rng = np.random.default_rng(853)
    offsets = rng.uniform(-1, 1, (len(xy), depth, 3))
    offsets[:, :, :2] -= offsets[:, :, :2].mean(axis=1, keepdims=True)
    offsets[:, :, :2] *= .5*(.25-abs(xy-centers))[:, None, :]
    offsets[:, :, 2] *= .19
    jitter = np.concatenate((offsets, offsets[:, ::-1]*[1, 1, -1]), axis=1)
    xyz = np.column_stack((np.repeat(xy, len(z), axis=0), np.tile(z, len(xy))))
    return xyz + jitter.reshape(-1, 3)


def floor_contact(incoming):
    """For downward contacts share one friction budget across all tangents."""
    tangent = incoming.copy()
    tangent[:, 1] = 0
    speed = np.linalg.norm(tangent, axis=1)
    scale = np.maximum(0, 1 + .8*incoming[:, 1]/np.maximum(speed, 1e-12))
    return tangent*scale[:, None]


def shear_return(trial, pressure):
    """Implicit rate hardening, expressed in grid and frame units."""
    static = .61 * pressure
    excess = np.maximum(0., trial-static)
    span = .38 * static
    q = 10 * DT * .279 * np.sqrt(pressure) / .48
    total = excess + span + q
    increment = 2*excess*span / np.maximum(1e-12, total + np.sqrt(
        np.maximum(0., total**2 - 4*excess*span)))
    return np.minimum(trial, static + increment)


def smooth(lo, hi, x):
    u = np.clip((x-lo)/(hi-lo), 0., 1.)
    return u*u*(3-2*u)


def settle(previous, velocity, affine, density):
    """Dissipate slow, supported motion and subcell spin in dense sand."""
    support = smooth(-1., -.72, (velocity[:, 1]-previous[:, 1])/(DT*GRAVITY))
    speed = np.linalg.norm(velocity, axis=1)
    strain = np.linalg.norm(affine + affine.transpose(0, 2, 1), axis=(1, 2))*.5
    contact = support*smooth(.15, .55, density)
    quiet = contact*(1-smooth(.002, .018, speed))*(1-smooth(.004, .03, strain))
    spin = .5*(affine-affine.transpose(0, 2, 1))
    affine -= (.12*contact + .42*quiet)[:, None, None]*spin
    velocity *= (1-.55*quiet)[:, None]


class Slab:
    def __init__(self, depth, model='settle'):
        self.model = model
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

    def stencil(self):
        base = np.floor(self.x-.5).astype(int)
        f = self.x-base
        w = np.stack((.5*(1.5-f)**2, .75-(f-1)**2, .5*(f-.5)**2), axis=1)
        weights = w[:, self.offsets[:, 0], 0]
        for j in range(1, len(self.shape)):
            weights *= w[:, self.offsets[:, j], j]
        nodes = (base @ self.strides)[:, None] + self.offsets @ self.strides
        return nodes, weights, self.offsets-f[:, None, :]

    def stress(self):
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
        limit = .61*pressure if self.model == 'constant' else shear_return(tau, pressure)
        dev *= np.minimum(1., limit/np.maximum(tau, 1e-12))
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
        velocity[hit] = floor_contact(velocity[hit])
        velocity[(coords <= 2) | (coords >= self.shape-3)] = 0
        u[active] = velocity
        samples = u[nodes]*weights[:, :, None]
        previous = self.v
        self.v = samples.sum(axis=1)
        self.C = 4*np.einsum('nki,nkj->nij', samples, delta)
        if self.model == 'settle':
            density = (grid[nodes]*weights).sum(axis=1)
            settle(previous, self.v, self.C, density)
        self.x = np.clip(self.x+DT*self.v, [2, FLOOR, 2][:len(self.shape)], self.shape-3)
        if not np.isfinite(self.x).all() or not np.isclose(self.grid_mass, len(self.x)*self.mass):
            raise ArithmeticError('Nonfinite state or incomplete mass transfer')


def simulate(depth, frames=FRAMES, model='settle'):
    sim = Slab(depth, model)
    history = [sim.x.copy()]
    for _ in range(1, frames):
        for _ in range(SUBSTEPS):
            sim.step()
        history.append(sim.x.copy())
    return np.asarray(history, dtype=np.float32)


def export(path, planar, volume):
    def encode(points):
        return base64.b64encode(np.rint(points*512).astype('<u2').tobytes()).decode()
    payload = dict(frames=len(planar), planar=encode(planar), volume=encode(volume))
    template = Path(__file__).with_name('slab.html').read_text(encoding='utf8')
    path.write_text(template.replace('__DATA__', json.dumps(payload)), encoding='utf8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--depth', type=int, choices=range(1, 7), default=3)
    parser.add_argument('--model', choices=('constant', 'rate', 'settle'), default='settle')
    parser.add_argument('--name', type=clip_name, default='slab')
    args = parser.parse_args()
    base = ROOT/'build'/args.name
    base.parent.mkdir(exist_ok=True)
    xy, xyz = simulate(0, model=args.model), simulate(args.depth, model=args.model)
    np.savez_compressed(base.with_suffix('.npz'), planar=xy, volume=xyz)
    export(base.with_suffix('.html'), xy, xyz)
    print(base.with_suffix('.html'))
