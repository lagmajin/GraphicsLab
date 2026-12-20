"""Pack sampling tables into existing SLM1 storage, after BVH ordering."""
import argparse
import os
from pathlib import Path
import struct
import numpy as np

LUMA = np.array([0.2126, 0.7152, 0.0722])


def distribution(mass):
    cumulative = np.cumsum(mass, axis=-1, dtype=np.float64)
    total = cumulative[..., -1:]
    cdf = (cumulative / np.where(total > 0, total, 1)).astype("<f4")
    # Use the actual widths after rounding. Zero-width bins retain BSDF support.
    return cdf, np.diff(cdf, axis=-1, prepend=np.float32(0))


def mesh_table(tris, luma, weights=None):
    p = tris[:, :12].reshape(-1, 3, 4)[:, :, :3].astype(np.float64)
    areas = np.linalg.norm(np.cross(p[:, 1]-p[:, 0], p[:, 2]-p[:, 0]), axis=1) / 2
    mass = areas * (luma[tris[:, 36].view("<i4")] if weights is None else weights)
    if not np.isfinite(mass).all() or np.any(mass < 0):
        raise ValueError("Invalid mesh light weights")
    if not np.any(mass):
        return False
    cdf, probability = distribution(mass)
    tris[:, 37] = cdf
    tris[:, 38] = np.divide(probability, areas, out=np.zeros_like(areas), where=areas > 0)
    return True


def environment_table(rgb):
    if rgb.ndim != 3 or rgb.shape[2] != 3 or not np.isfinite(rgb).all() or np.any(rgb < 0):
        raise ValueError("Expected finite, nonnegative linear RGB")
    h, w, _ = rgb.shape
    omega = -np.diff(np.cos(np.linspace(0, np.pi, h+1))) * (2*np.pi/w)
    # Bound temporary FP64 arrays while retaining the original summation order.
    step = max(1, 262144 // w)
    totals = np.empty(h)
    for y in range(0, h, step):
        sl = slice(y, y+step)
        totals[sl] = ((rgb[sl] @ LUMA) * omega[sl, None]).sum(axis=1)
    black = not totals.any()
    rows, py = distribution(omega * w if black else totals)
    cells = np.empty((h, w, 4), dtype="<f4")
    cells[..., :3] = rgb
    columns = np.empty((h, w), dtype="<f4")
    for y in range(0, h, step):
        sl = slice(y, y+step)
        mass = (rgb[sl] @ LUMA) * omega[sl, None]
        if black:
            mass[:] = omega[sl, None]
        columns[sl], px = distribution(mass)
        cells[sl, :, 3] = px * (py[sl] / omega[sl])[:, None]
    return cells, columns, rows


def environment_spread(pdf):
    """Effective solid angle divided by 4 pi, with bounded temporary storage."""
    h, w = pdf.shape
    omega = -np.diff(np.cos(np.linspace(0, np.pi, h+1))) * (2*np.pi/w)
    second = np.einsum("ij,ij->i", pdf, pdf, dtype=np.float64)
    return min(1., 1./max(1., 4*np.pi*(omega @ second)))


def read_texture(path, allow_srgb=False):
    os.environ["OPENCV_IO_ENABLE_OPENEXR"] = "1"
    import cv2
    image = cv2.imread(str(path), cv2.IMREAD_UNCHANGED)
    if image is None or image.ndim != 3 or image.shape[2] < 3:
        raise ValueError(f"Expected RGB image: {path}")
    rgb = image[:, :, 2::-1]
    if allow_srgb and rgb.dtype in (np.uint8, np.uint16):
        v = rgb.astype(np.float32) / np.iinfo(rgb.dtype).max
        rgb = np.where(v <= .04045, v/12.92, ((v+.055)/1.055)**2.4)
    if rgb.dtype != np.float32 or not np.isfinite(rgb).all() or np.any(rgb < 0):
        raise ValueError(f"Expected nonnegative linear HDR/EXR or sRGB emission image: {path}")
    return rgb


def probe_luma(light, uv, linear):
    h, w = light.shape
    p = (uv % 1.0) * [w, h]
    if not linear:
        return light[p[..., 1].astype(int) % h, p[..., 0].astype(int) % w]
    p -= .5
    a = np.floor(p).astype(int)
    x, y = a[..., 0], a[..., 1]
    u, v = np.moveaxis(p-a, -1, 0)
    # NumPy negative indices wrap the lower neighbor at the seam.
    X, Y = (x+1) % w, (y+1) % h
    return ((1-v)*((1-u)*light[y,x] + u*light[y,X]) +
            v*((1-u)*light[Y,x] + u*light[Y,X]))


def textured_weights(uv, rgb, tint, linear=True):
    # Four probes per equal-area proposal bin in the square-to-triangle map.
    y, x = np.mgrid[0:8, 0:8].reshape(2, -1)
    s, t = np.sqrt((x+.5)/8), (y+.5)/8
    bary = np.stack([1-s, s*(1-t), s*t], axis=-1)
    light = rgb @ (LUMA * tint)
    cdfs = np.empty((len(uv), 16), dtype="<f4")
    avg = np.empty(len(uv))
    floor = .02 * light.mean()
    for start in range(0, len(uv), 4096):
        sl = slice(start, start+4096)
        samples = probe_luma(light, bary @ uv[sl], linear)
        weights = samples.reshape(-1, 4, 2, 4, 2).mean(axis=(2, 4)).reshape(-1, 16)
        weights += floor  # retain support for narrow highlights missed by probes
        avg[sl] = weights.mean(axis=1)
        cdfs[sl], _ = distribution(weights)
    return avg, cdfs


def mip_levels(rgb):
    """Area-average in linear radiance, including odd last rows and columns."""
    import cv2
    h, w = rgb.shape[:2]
    while max(h, w) > 1:
        h, w = max(1, h//2), max(1, w//2)
        rgb = cv2.resize(rgb, (w, h), interpolation=cv2.INTER_AREA)
        yield rgb


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("binary", type=Path)
    ap.add_argument("--luma", required=True)
    ap.add_argument("--map", type=Path)
    ap.add_argument("--emission", action="append", nargs=5, default=[])
    ap.add_argument("--filter", choices=("nearest", "bilinear", "trilinear"), default="trilinear")
    args = ap.parse_args()
    luma = np.array([float(v) for v in args.luma.split(",")])
    with args.binary.open("r+b") as file:
        magic, version, nt, nb = struct.unpack("<4sIII", file.read(16))
        if (magic, version) != (b"SLM1", 1):
            raise ValueError("Expected SLM1")
        tris = np.fromfile(file, "<f4", count=nt*40).reshape(nt, 40)
        file.seek(0, 2)
        base = file.tell()
        if base != 16 + nt*160 + nb*48:
            raise ValueError("Invalid geometry length")

        def append(array):
            offset = (file.tell()-base)//4
            array.astype("<f4", copy=False).tofile(file)
            return offset

        if args.map:
            cells, columns, rows = environment_table(read_texture(args.map))
            h, w = columns.shape
            append(cells)
            append(columns)
            append(rows)
            print(f"#define ENV_WIDTH {w}\n#define ENV_HEIGHT {h}")
            print(f"#define ENV_PRODUCT_SPREAD {environment_spread(cells[...,3]):.9e}")
            del cells, columns, rows
        ids = tris[:, 36].view("<i4")
        weights = luma[ids]
        descriptors = ["int3(0,0,0)"] * len(luma)
        cache = {}
        for index, path, *tint in args.emission:
            index = int(index)
            path = Path(path).resolve()
            if path not in cache:
                rgb = read_texture(path, True)
                h, w = rgb.shape[:2]
                cache[path] = (append(rgb), rgb)
                if args.filter == "trilinear":
                    for level in mip_levels(rgb):
                        append(level)
            offset, rgb = cache[path]
            h, w = rgb.shape[:2]
            descriptors[index] = f"int3({offset},{w},{h})"
            selected = np.flatnonzero(ids == index)
            if selected.size:
                uv = tris[selected, 24:36].reshape(-1, 3, 4)[:, :, :2]
                avg, cdf = textured_weights(uv, rgb, np.array(tint, dtype=float), args.filter != "nearest")
                weights[selected] = avg
                start = append(cdf)
                tris.view("<i4")[selected, 39] = 1 + start + np.arange(len(selected))*16
        if args.emission:
            print("#define HAS_EMISSION_MAPS")
            print("#define EMISSION_" + args.filter.upper())
            print("static const int3 g_emissionMaps[] = {" + ",".join(descriptors) + "};")
        file.write(bytes(-(file.tell()-base) % 48))
        records = (file.tell()-base)//48
        file.seek(12)
        file.write(struct.pack("<I", nb + records))
        if nt and mesh_table(tris, luma, weights):
            file.seek(16)
            tris.tofile(file)
            print("#define HAS_MESH_LIGHTS")
            mass = np.diff(tris[:,37], prepend=np.float32(0))
            # Use stable material IDs across triangles of the same emitter.
            groups = np.unique(ids[weights > 0])
            slots = np.zeros(len(luma), dtype=int)
            slots[groups] = np.arange(groups.size)
            print(f"#define FG_MESH_GROUPS {groups.size}")
            print("static const uint fgMeshSlot[] = {" + ",".join(map(str, slots)) + "};")
            diversity = np.clip(1-np.dot(mass,mass),0,1)
            print(f"#define MESH_PRODUCT_DIVERSITY {diversity:.9e}")


if __name__ == "__main__":
    main()
