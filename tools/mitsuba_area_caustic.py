"""Validate Mitsuba's prb_projective on a known caustic (area emitter).

Same glass sphere over a diffuse floor, but lit by a small square area
emitter instead of a directional sun. If the photon integrator works, the
floor under the sphere shows a focused caustic much brighter than the rest.

Run with LLVM enabled:
  set DRJIT_LIBLLVM_PATH=...\\LLVM-C.dll
  .\\tools\\mitsuba-venv\\Scripts\\python.exe <this file>
"""
import os

import mitsuba as mi
import numpy as np

mi.set_variant("llvm_ad_rgb")

WIDTH, HEIGHT = 256, 160
SPP = 256

scene = mi.load_dict({
    "type": "scene",
    "integrator": {"type": "prb_projective", "max_depth": 12},
    "sensor": {
        "type": "perspective",
        "fov": 27.0,
        "fov_axis": "y",
        "to_world": mi.ScalarTransform4f.look_at(
            origin=[0.0, 0.30, -0.55], target=[0.0, 0.05, 0.10], up=[0.0, 1.0, 0.0]
        ),
        "film": {"type": "hdrfilm", "width": WIDTH, "height": HEIGHT, "rfilter": {"type": "box"}},
        "sampler": {"type": "independent", "sample_count": SPP},
    },
    # 4 cm square emitter 1 m above the ball, pointing down.
    "emitter": {
        "type": "rectangle",
        "to_world": mi.ScalarTransform4f.translate([0.0, 1.0, 0.10])
        @ mi.ScalarTransform4f.rotate(axis=[1, 0, 0], angle=90.0)
        @ mi.ScalarTransform4f.scale([0.02, 0.02, 1.0]),
        "emitter": {"type": "area", "radiance": {"type": "rgb", "value": [4000.0, 4000.0, 4000.0]}},
    },
    "glass_ball": {
        "type": "sphere",
        "center": [0.0, 0.16, 0.10],
        "radius": 0.06,
        "bsdf": {"type": "dielectric", "int_ior": 1.52, "ext_ior": 1.0},
    },
    "floor": {
        "type": "rectangle",
        "bsdf": {"type": "diffuse", "reflectance": {"type": "rgb", "value": [0.5, 0.5, 0.5]}},
        "to_world": mi.ScalarTransform4f.rotate(axis=[1, 0, 0], angle=-90.0).scale([100.0, 100.0, 1.0]),
    },
})

print(f"rendering area-emitter caustic test ({WIDTH}x{HEIGHT}, {SPP} spp) ...", flush=True)
img = mi.render(scene, spp=SPP)
arr = np.array(img, dtype=np.float64)[..., :3]
lum = arr[..., 0] * 0.2126 + arr[..., 1] * 0.7152 + arr[..., 2] * 0.0722
h = lum.shape[0]
floor = lum[int(h * 0.45):]
print(f"floor: median={np.median(floor):.4f} max={floor.max():.4f} p99.9={np.percentile(floor, 99.9):.4f}")
ys, xs = np.where(lum[int(h * 0.45):] > 5.0 * np.median(floor))
if len(ys):
    print(f"caustic pixels (>5x median): {len(ys)} centroid x={xs.mean():.0f} y={ys.mean() + int(h * 0.45):.0f}")
else:
    print("no caustic pixels above 5x the floor median")

x = arr / 8.0
tm = x / (1.0 + x)
out = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "captures", "mitsuba_area_caustic.png")
mi.util.write_bitmap(out, mi.Bitmap(tm, mi.Bitmap.PixelFormat.RGB))
print(f"wrote {out}")
