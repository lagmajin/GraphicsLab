"""Mitsuba 3 reference render for the generic path tracer.

Renders a simplified version of scenes/caustic_test.json (a glass sphere over a
diffuse floor lit by a directional sun) so the caustic pattern can be compared
against our HLSL renderer.

Run with the bundled venv:
  .\\tools\\mitsuba-venv\\Scripts\\python.exe .\\tools\\mitsuba_ref.py
"""
import os
import sys

import mitsuba as mi

mi.set_variant("scalar_rgb")

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "captures", "mitsuba_ref.png")

sun_dir = [0.35, 0.55, 1.0]  # toward the sun, same as the scene JSON
norm = sum(c * c for c in sun_dir) ** 0.5
light_dir = [-c / norm for c in sun_dir]  # propagation direction

scene = mi.load_dict({
    "type": "scene",
    "integrator": {"type": "sppm", "photon_count": 200000, "radius": 0.02},
    "sensor": {
        "type": "perspective",
        "fov": 40.0,
        "to_world": mi.ScalarTransform4f.look_at(
            origin=[0.0, 0.52, -0.95], target=[0.0, 0.34, 0.60], up=[0.0, 1.0, 0.0]
        ),
        "film": {
            "type": "hdrfilm",
            "width": 256,
            "height": 160,
            "rfilter": {"type": "box"},
        },
        "sampler": {"type": "independent", "sample_count": 64},
    },
    "sun": {
        "type": "directional",
        "direction": light_dir,
        "irradiance": {"type": "rgb", "value": [55.0, 52.0, 47.0]},
    },
    "sky": {"type": "constant", "radiance": {"type": "rgb", "value": [0.3, 0.35, 0.45]}},
    "glass_ball": {
        "type": "sphere",
        "center": [0.0, 0.46, 0.35],
        "radius": 0.06,
        "bsdf": {"type": "dielectric", "int_ior": 1.52, "ext_ior": 1.0},
    },
    "floor": {
        "type": "rectangle",
        "bsdf": {
            "type": "diffuse",
            "reflectance": {"type": "rgb", "value": [0.52, 0.49, 0.42]},
        },
        "to_world": mi.ScalarTransform4f.rotate(axis=[1, 0, 0], angle=-90.0).scale([100.0, 100.0, 1.0]),
    },
})

print("rendering Mitsuba reference ...", flush=True)
img = mi.render(scene, spp=64)
arr = mi.TensorXf(img).numpy()
# Reinhard tone map so the HDR result can be written as a PNG.
x = arr / 20.0
tm = x / (1.0 + x)
bitmap = mi.Bitmap(tm, mi.Bitmap.PixelFormat.RGB)
mi.util.write_bitmap(OUT, bitmap)
print(f"wrote {OUT}", flush=True)
