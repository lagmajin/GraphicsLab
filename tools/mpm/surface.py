"""Surface Nets extraction from MPM particle positions (NumPy only)."""
import numpy as np

CORNERS = [(0, 0, 0), (1, 0, 0), (0, 1, 0), (1, 1, 0),
           (0, 0, 1), (1, 0, 1), (0, 1, 1), (1, 1, 1)]
EDGES = [(0, 1), (2, 3), (4, 5), (6, 7),
         (0, 2), (1, 3), (4, 6), (5, 7),
         (0, 4), (1, 5), (2, 6), (3, 7)]


def density_grid(positions, origin, spacing, shape, smooth=2):
    """Trilinear particle splat followed by separable [1,2,1] smoothing."""
    u = (positions - np.asarray(origin, np.float32)) / spacing
    base = np.floor(u).astype(np.int32)
    f = u - base
    d = np.zeros(shape, np.float32)
    for dx, dy, dz in CORNERS:
        w = ((f[:, 0] if dx else 1 - f[:, 0]) *
             (f[:, 1] if dy else 1 - f[:, 1]) *
             (f[:, 2] if dz else 1 - f[:, 2]))
        idx = base + np.array([dx, dy, dz], np.int32)
        ok = ((idx >= 0) & (idx < np.asarray(shape))).all(axis=1)
        np.add.at(d, (idx[ok, 0], idx[ok, 1], idx[ok, 2]), w[ok])
    for _ in range(smooth):
        for ax in range(3):
            pad = [(1, 1) if i == ax else (0, 0) for i in range(3)]
            p = np.pad(d, pad, mode='edge')
            a = [slice(None)] * 3
            b = [slice(None)] * 3
            c = [slice(None)] * 3
            a[ax], b[ax], c[ax] = slice(0, -2), slice(1, -1), slice(2, None)
            d = 0.25 * p[tuple(a)] + 0.5 * p[tuple(b)] + 0.25 * p[tuple(c)]
    return d / spacing**3


def sample_field(field, u):
    """Trilinear sample of a 3D array at continuous grid coordinates u."""
    shape = np.asarray(field.shape)
    base = np.floor(u).astype(np.int32)
    base = np.clip(base, 0, shape - 2)
    f = np.clip(u - base, 0, 1)
    out = np.zeros(len(u), field.dtype)
    for dx, dy, dz in CORNERS:
        w = ((f[:, 0] if dx else 1 - f[:, 0]) *
             (f[:, 1] if dy else 1 - f[:, 1]) *
             (f[:, 2] if dz else 1 - f[:, 2]))
        out += field[base[:, 0] + dx, base[:, 1] + dy, base[:, 2] + dz] * w
    return out


def surface_nets(d, iso, origin, spacing):
    """Extract a quad mesh from a scalar grid with Surface Nets."""
    inside = d >= iso
    nx, ny, nz = d.shape
    cshape = (nx - 1, ny - 1, nz - 1)
    any_in = np.zeros(cshape, bool)
    all_in = np.ones(cshape, bool)
    for dx, dy, dz in CORNERS:
        c = inside[dx:dx + nx - 1, dy:dy + ny - 1, dz:dz + nz - 1]
        any_in |= c
        all_in &= c
    active = any_in & ~all_in
    idx = np.argwhere(active)
    if len(idx) == 0:
        return np.zeros((0, 3), np.float32), np.zeros((0, 3), np.float32), np.zeros((0, 3), np.int32)
    vals = np.stack([d[idx[:, 0] + dx, idx[:, 1] + dy, idx[:, 2] + dz]
                     for dx, dy, dz in CORNERS], axis=1)
    ins = vals >= iso
    pos_sum = np.zeros((len(idx), 3), np.float32)
    count = np.zeros(len(idx), np.float32)
    for a, b in EDGES:
        diff = ins[:, a] != ins[:, b]
        if not diff.any():
            continue
        da, db = vals[:, a], vals[:, b]
        t = np.clip((iso - da) / np.where(np.abs(db - da) > 1e-9, db - da, 1.0), 0, 1)
        ca = np.asarray(CORNERS[a], np.float32)
        cb = np.asarray(CORNERS[b], np.float32)
        pos_sum += (ca + t[:, None] * (cb - ca)) * diff[:, None]
        count += diff
    local = pos_sum / np.maximum(count, 1)[:, None]
    verts = (np.asarray(origin, np.float32) +
             (idx.astype(np.float32) + local) * spacing)
    cell_id = np.full(cshape, -1, np.int32)
    cell_id[active] = np.arange(len(idx), dtype=np.int32)
    tris = []

    def add_quads(ids):
        valid = (ids >= 0).all(axis=1)
        q = ids[valid]
        if len(q):
            tris.append(np.concatenate([q[:, [0, 1, 2]], q[:, [0, 2, 3]]], axis=0))

    # Edges along x, y and z. Each sign-changing edge joins four cells.
    m = inside[:-1, 1:-1, 1:-1] != inside[1:, 1:-1, 1:-1]
    e = np.argwhere(m)
    if len(e):
        i, j, k = e[:, 0], e[:, 1] + 1, e[:, 2] + 1
        add_quads(np.stack([cell_id[i, j - 1, k - 1], cell_id[i, j, k - 1],
                            cell_id[i, j, k], cell_id[i, j - 1, k]], axis=1))
    m = inside[1:-1, :-1, 1:-1] != inside[1:-1, 1:, 1:-1]
    e = np.argwhere(m)
    if len(e):
        i, j, k = e[:, 0] + 1, e[:, 1], e[:, 2] + 1
        add_quads(np.stack([cell_id[i - 1, j, k - 1], cell_id[i - 1, j, k],
                            cell_id[i, j, k], cell_id[i, j, k - 1]], axis=1))
    m = inside[1:-1, 1:-1, :-1] != inside[1:-1, 1:-1, 1:]
    e = np.argwhere(m)
    if len(e):
        i, j, k = e[:, 0] + 1, e[:, 1] + 1, e[:, 2]
        add_quads(np.stack([cell_id[i - 1, j - 1, k], cell_id[i, j - 1, k],
                            cell_id[i, j, k], cell_id[i - 1, j, k]], axis=1))
    tri = np.concatenate(tris, axis=0) if tris else np.zeros((0, 3), np.int32)

    # Outward normals from the density gradient (density is high inside).
    grad = np.stack(np.gradient(d, spacing, spacing, spacing), axis=-1)
    u = (verts - np.asarray(origin, np.float32)) / spacing
    n = -np.stack([sample_field(grad[..., j], u) for j in range(3)], axis=1)
    length = np.linalg.norm(n, axis=1, keepdims=True)
    n = np.where(length > 1e-6, n / np.maximum(length, 1e-6), np.array([0, 1, 0], np.float32))
    return verts.astype(np.float32), n.astype(np.float32), tri.astype(np.int32)


def spray_points(positions, velocity, field, origin, spacing, iso, limit=1600,
                 seed=0, speed_min=0.45, density_max=None):
    """Pick fast, loose surface particles as snow dust for one frame."""
    u = (positions - np.asarray(origin, np.float32)) / spacing
    dens = sample_field(field, u)
    speed = np.linalg.norm(velocity, axis=1)
    if density_max is None:
        density_max = iso * 0.75
    mask = (dens < density_max) & (speed > speed_min)
    idx = np.flatnonzero(mask)
    if len(idx) > limit:
        idx = np.random.default_rng(seed).choice(idx, limit, replace=False)
    return positions[idx].astype(np.float32)


def extract(positions, spacing=2.0, iso=0.42, origin=(0, 0, 0), shape=None, smooth=1):
    """Build a surface mesh for one frame of particle positions."""
    if shape is None:
        shape = tuple(int(np.ceil((96 - o) / spacing)) + 1 for o in origin)
    d = density_grid(positions, origin, spacing, shape, smooth)
    verts, normals, tris = surface_nets(d, iso, origin, spacing)
    return verts, normals, tris, d
