"""Floor-patch match for scenes/caustic_patch.json (temp comparison).

The 8x8 cm patch sits inside the ball's umbra, so the patch only receives
caustic light - the Mitsuba image needs no diff against a no-ball variant.
"""
import os

import mitsuba as mi
import numpy as np

mi.set_variant("llvm_ad_rgb")

WIDTH, HEIGHT = int(os.environ.get("MT_W", "378")), int(os.environ.get("MT_H", "191"))
SPP = int(os.environ.get("MT_SPP", "1024"))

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
        "sampler": {"type": "independent", "sample_count": SPP, "seed": int(os.environ.get("MT_SEED", "0"))},
    },
    "emitter": {
        "type": "sphere",
        "center": [0.0, 0.9, 0.10],
        "radius": 0.03,
        "emitter": {"type": "area", "radiance": {"type": "rgb", "value": [5000.0, 5000.0, 5000.0]}},
    },
    "sky": {"type": "constant", "radiance": {"type": "rgb", "value": [0.005, 0.008, 0.015]}},
    "glass_ball": {
        "type": "sphere",
        "center": [0.0, 0.16, 0.10],
        "radius": 0.06,
        "bsdf": {"type": "dielectric", "int_ior": 1.52, "ext_ior": 1.0},
    },
    "floor_patch": {
        "type": "rectangle",
        "bsdf": {"type": "diffuse", "reflectance": {"type": "rgb", "value": [0.5, 0.5, 0.5]}},
        "to_world": mi.ScalarTransform4f.translate([0.0, 0.0, 0.10])
        @ mi.ScalarTransform4f.rotate(axis=[1, 0, 0], angle=-90.0)
        @ mi.ScalarTransform4f.scale([0.04, 0.04, 1.0]),
    },
})

img = mi.render(scene, spp=SPP)
arr = np.array(img, dtype=np.float64)[..., :3]
out = os.environ.get("MT_OUT", r"J:\dev\ShaderLab\captures\mitsuba_patch.npy")
np.save(out, arr)
print(f"saved {out} {arr.shape}")
