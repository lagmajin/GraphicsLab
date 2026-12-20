"""Independent CUDA reference for many_lights and roughplastic_sweep, frame zero."""
import argparse
import json
from pathlib import Path
import subprocess
import numpy as np
import mitsuba as mi


def geometry(path):
    # Use the renderer's glTF world transform and normals, without its BVH.
    script = Path(__file__).with_name("gltf_mesh.ps1")
    command = "& $env:MI_GLTF_SCRIPT -Path $env:MI_GLTF_ASSET | ConvertTo-Json -Depth 6 -Compress"
    import os
    raw = subprocess.check_output(["pwsh", "-NoProfile", "-Command", command],
                                  env=dict(os.environ, MI_GLTF_SCRIPT=str(script.resolve()),
                                           MI_GLTF_ASSET=str(path.resolve())))
    return json.loads(raw)


def render(out, spp, width, height, variant, diffuse, compare, paint):
    if min(spp, width, height) < 1:
        raise ValueError("Positive dimensions and spp required")
    mi.set_variant(variant)
    root = Path(__file__).resolve().parents[1] / "scenes"
    if paint and diffuse:
        raise ValueError("Paint needs the coated BSDF")
    name = "roughplastic_sweep.json" if paint else "many_lights.json"
    config = json.loads((root / name).read_text(encoding="utf-8-sig"))
    c = config["camera"]
    T = mi.ScalarTransform4f
    fov = np.degrees(2*np.arctan(.5*c["sensorHeightMm"]/c["focalLengthMm"]))
    scene = dict(type="scene", integrator=dict(type="path", max_depth=14, rr_depth=3),
                 sensor=dict(type="perspective", fov=float(fov), fov_axis="y",
                             to_world=T.look_at(origin=c["position"], target=c["target"], up=c["up"]),
                             film=dict(type="hdrfilm", width=width, height=height,
                                       rfilter=dict(type="box"))))
    for obj in config["objects"]:
        mat = config["materials"][obj["material"]]
        bsdf = mi.load_dict(dict(type="twosided", bsdf=dict(type="roughplastic",
            distribution="ggx", alpha=mat["rough"]**2, int_ior=1.5,
            diffuse_reflectance=dict(type="rgb", value=mat["albedo"]))))
        if diffuse:
            bsdf = mi.load_dict(dict(type="twosided", bsdf=dict(type="diffuse",
                reflectance=dict(type="rgb", value=mat["albedo"]))))
        if paint:
            assert obj["type"] == "sphere" and mat["clearcoat"] == 1
            resin = mi.load_dict(dict(type="roughplastic", nonlinear=True,
                distribution="ggx", alpha=mat["clearcoatRoughness"]**2,
                int_ior=1.5, ext_ior=1., diffuse_reflectance=dict(type="rgb", value=mat["albedo"])))
            shape = dict(type="sphere", center=obj["center"], radius=obj["radius"], bsdf=resin)
        elif obj["type"] == "mesh":
            tri = geometry(root / obj["asset"])
            props = mi.Properties()
            props["bsdf"] = bsdf
            shape = mi.Mesh(obj["name"], len(tri)*3, len(tri), props, has_vertex_normals=True)
            params = mi.traverse(shape)
            for key, prefix in [("vertex_positions", "p"), ("vertex_normals", "n")]:
                params[key] = np.asarray([t[prefix+str(i)] for t in tri for i in range(3)],
                                         dtype=np.float32).ravel()
            params["faces"] = np.arange(len(tri)*3, dtype=np.uint32)
            params.update()
        elif obj["type"] == "box":
            shape = dict(type="cube", bsdf=bsdf,
                         to_world=T.translate(obj["center"]) @ T.scale([x*.5 for x in obj["size"]]))
        else:
            assert obj["type"] == "plane" and obj["normal"] == [0,1,0]
            shape = dict(type="rectangle", bsdf=bsdf,
                         to_world=T.translate(obj["center"]) @ T.rotate([1,0,0], -90) @ T.scale(500))
        scene[obj["name"]] = shape
    for i, light in enumerate(config["lights"]):
        assert light["type"] == "point" and light["radius"] == 0
        scene[f"light{i}"] = dict(type="point", position=light["position"],
                intensity=dict(type="rgb", value=[x*light["intensity"] for x in light["color"]]))
    world = mi.load_dict(scene)
    out.mkdir(parents=True, exist_ok=True)
    # Mitsuba perspective film has local +X to the left.
    total = np.zeros((height, width, 3), dtype=np.float64)
    for start in range(0, spp, 128):
        n = min(128, spp-start)
        total += n * np.asarray(mi.render(world, spp=n, seed=321+start))[:, ::-1]
    rgb = (total / spp).astype(np.float32)
    if not np.isfinite(rgb).all():
        raise ValueError("Nonfinite reference")
    mi.Bitmap(rgb).write(str(out / "reference.exr"))
    print(mi.__version__, variant, spp, rgb.mean(), rgb.max())
    if compare:
        images = []
        for file in compare:
            other = np.asarray(mi.Bitmap(str(file)), dtype=np.float32)
            if other.shape != rgb.shape or not np.isfinite(other).all():
                raise ValueError(str(file))
            delta = np.log1p(np.maximum(other, 0))-np.log1p(np.maximum(rgb, 0))
            print(file, "mean", other.mean(), "log RMSE", np.sqrt(np.mean(delta**2)),
                  "positive p99.9", np.percentile((other-rgb).max(axis=-1), 99.9))
            images.append(other)
        pair = np.concatenate([*images, rgb], axis=1)
        # Same display transform on all panels, no per-image normalization.
        mi.Bitmap((255*np.clip(pair, 0, 1)**.45).astype(np.uint8)).write(str(out / "comparison.png"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--spp", type=int, default=1024)
    parser.add_argument("--width", type=int, default=256)
    parser.add_argument("--height", type=int, default=144)
    parser.add_argument("--variant", default="cuda_ad_rgb")
    parser.add_argument("--paint", action="store_true")
    parser.add_argument("--diffuse", action="store_true")
    parser.add_argument("--compare", type=Path, nargs="+", help="Linear EXRs in display order; reference last")
    args = parser.parse_args()
    render(**vars(args))
