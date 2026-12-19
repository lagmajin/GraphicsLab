"""Mitsuba 3 reference render for the generic path tracer.

Renders the same scene as scenes/caustic_ref.json (a glass sphere close to a
diffuse floor lit by a vertical sun) so caustic position and spread can be
compared against our HLSL renderer.

With the LLVM backend available the photon-based `prb_projective` integrator is
used, which resolves caustics; otherwise it falls back to plain path tracing
(SDS caustics are found through diffuse-then-specular sampling, just noisily).

Run with the bundled venv:
  .\\tools\\mitsuba-venv\\Scripts\\python.exe .\\tools\\mitsuba_ref.py
"""
import os

import mitsuba as mi

# The LLVM backend needs LLVM-C.dll; point DRJIT_LIBLLVM_PATH at it (e.g. the
# one shipped with Visual Studio) to unlock the photon-based integrators.
try:
    mi.set_variant("llvm_ad_rgb")
    INTEGRATOR = {"type": "prb_projective", "max_depth": 12}
except ImportError:
    mi.set_variant("scalar_rgb")
    INTEGRATOR = {"type": "path", "max_depth": 12}

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "captures", "mitsuba_ref.png")

# Same 378x191 frame the swapchain clamps our 320x200 request to.
WIDTH, HEIGHT = 378, 191
SPP = 512

scene = mi.load_dict({
    "type": "scene",
    "integrator": INTEGRATOR,
    "sensor": {
        "type": "perspective",
        "fov": 27.0,
        "fov_axis": "y",  # our camera's 27 deg is the vertical FOV
        "to_world": mi.ScalarTransform4f.look_at(
            origin=[0.0, 0.30, -0.55], target=[0.0, 0.05, 0.10], up=[0.0, 1.0, 0.0]
        ),
        "film": {
            "type": "hdrfilm",
            "width": WIDTH,
            "height": HEIGHT,
            "rfilter": {"type": "box"},
        },
        "sampler": {"type": "independent", "sample_count": SPP},
    },
    "sun": {
        "type": "directional",
        "direction": [0.0, -1.0, 0.0],
        "irradiance": {"type": "rgb", "value": [55.0, 55.0, 55.0]},
    },
    "sky": {"type": "constant", "radiance": {"type": "rgb", "value": [0.03, 0.045, 0.09]}},
    "glass_ball": {
        "type": "sphere",
        "center": [0.0, float(os.environ.get("BALL_Y", "0.16")), 0.10],
        "radius": 0.06,
        "bsdf": {"type": "dielectric", "int_ior": 1.52, "ext_ior": 1.0},
    },
    "floor": {
        "type": "rectangle",
        "bsdf": {
            "type": "diffuse",
            "reflectance": {"type": "rgb", "value": [0.5, 0.5, 0.5]},
        },
        "to_world": mi.ScalarTransform4f.rotate(axis=[1, 0, 0], angle=-90.0).scale([100.0, 100.0, 1.0]),
    },
})

print(f"rendering Mitsuba reference ({WIDTH}x{HEIGHT}, {SPP} spp) ...", flush=True)
img = mi.render(scene, spp=SPP)
arr = mi.TensorXf(img).numpy()
# Reinhard tone map so the HDR result can be written as a PNG.
x = arr / 4.0
tm = x / (1.0 + x)
bitmap = mi.Bitmap(tm, mi.Bitmap.PixelFormat.RGB)
mi.util.write_bitmap(OUT, bitmap)
print(f"wrote {OUT}", flush=True)
