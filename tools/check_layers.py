"""Compare layered white-furnace rows to Mitsuba 3 in importance mode."""
import argparse
import json
from pathlib import Path
import numpy as np
import mitsuba as mi


def sample(kind, rough, mu, count=131072):
    material = dict(int_ior=1.5, ext_ior=1.)
    if kind == 3:
        material.update(type="thindielectric")
    else:
        material.update(distribution="ggx", alpha=rough**2)
        if kind == 4:
            material.update(type="roughdielectric")
        else:
            color = [0., 1., [.65, .35, .1]][kind]
            material.update(type="roughplastic", nonlinear=True,
                            diffuse_reflectance=dict(type="rgb", value=color))
    bsdf = mi.load_dict(material)
    si = mi.SurfaceInteraction3f()
    si.wi = mi.Vector3f(float(np.sqrt(1-mu*mu)), 0, mu)
    ctx = mi.BSDFContext(mi.TransportMode.Importance)
    rng = np.random.default_rng(189)
    u = rng.random((3, count), dtype=np.float32)
    bs, w = bsdf.sample(ctx, si, mi.Float(u[0]), mi.Point2f(u[1], u[2]))
    weight = np.asarray(w)
    if kind < 3:
        return weight.mean(axis=1, dtype=np.float64)
    z = np.asarray(bs.wo.z)
    wr = weight[0]*(z>0)
    wt = weight[0]*(z<0)
    return np.array([wr.mean(), wt.mean(), 0 if kind == 3 else (-wt*z).mean()])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run", type=Path)
    parser.add_argument("--variant", default="cuda_ad_rgb")
    args = parser.parse_args()
    mi.set_variant(args.variant)
    info = json.loads((args.run/"run.json").read_text(encoding="utf-8-sig"))
    if info.get("coatDirections") or not info["whiteFurnace"] or info["bsdfMode"] not in ("layered", "roughplastic", "walkcoat"):
        raise ValueError("Expected a layered, roughplastic or walkcoat white furnace")
    match = info["bsdfMode"] == "roughplastic" and not info["coatScatter"]
    data = np.asarray(mi.Bitmap(str(next((args.run/"raw").glob("*.exr")))))
    if not np.isfinite(data).all() or data.min()<0:
        raise ValueError("Invalid measurements")
    shader = data.mean(axis=1, dtype=np.float64).reshape(5,4,4,3)
    ref = np.array([[[sample(k,r,mu) for mu in (.1,.35,.7,1.)]
                     for r in (.25,.5,.65,1.)] for k in range(5)])
    errors = abs(shader-ref).max(axis=(1,2,3))
    print("Maximum absolute differences (black, white, pigment, slab, rough)", errors)
    print("R/T slab normal", shader[3,0,3], ref[3,0,3])
    print("Paint at roughness .25 normal", shader[2,0,3], ref[2,0,3])
    print("Paint at roughness 1 normal", shader[2,3,3], ref[2,3,3])
    np.savez(args.run/"layer_metrics.npz", shader=shader, mitsuba=ref)
    # At normal incidence F=0.04 and the two-interface sum is 2F/(1+F).
    slab = 2*.04/1.04
    # Mitsuba loses masked energy at a rough interface. The optional
    # two-sided completion has a different white-furnace expectation.
    if match:
        if errors[0]>.008 or errors[1]>.025 or errors[2]>.01:
            raise SystemExit("Roughplastic reference mismatch")
    elif abs(shader[1]-1).max()>.01:
        raise SystemExit("White substrate is not lossless")
    if info["bsdfMode"] == "layered" and (errors[0]>.008 or
            abs(shader[2,0,3]-ref[2,0,3]).max()>.025):
        raise SystemExit("Layered paint regression")
    if (not np.isfinite(ref).all() or
            abs(shader[3,:,3,0]-slab).max()>.003 or
            shader[:3].max()>1.01 or
            abs(shader[3,:,:,:2].sum(-1)-1).max()>.003 or
            shader[3,:,:,2].max()>1e-5 or errors[3]>.006 or errors[4]>.01):
        raise SystemExit("Layer transport regression")


if __name__ == "__main__":
    main()
