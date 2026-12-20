"""Fit reciprocal Poisson lobes to Smith multi-hit azimuth moments."""
from pathlib import Path
import numpy as np
from coat_walk import walk


def fit(mu, counts, moments):
    # E[-cos(phi)|i] = u_i * <u>, with projected multi-hit flux weights.
    # Least squares weighted by event count, using a bounded polar envelope.
    b = np.linspace(-1, .9999, 512)[:, None]
    envelope = np.sqrt((1-mu**2)/(1-b*mu**2))
    slope = (envelope @ moments) / np.maximum(envelope**2 @ counts, 1e-12)
    k = np.argmax(slope * (envelope @ moments))
    mean = np.average(envelope[k], weights=counts*mu)
    return np.clip(slope[k]/mean, 0, .99), b[k, 0]


def row(i):
    mu = (np.arange(16)+.5)/16
    counts, moments = np.zeros((2,len(mu)))
    for j, cosine in enumerate(mu):
        rng = np.random.default_rng([9097,i,j])
        for _ in range(8):
            p = walk(i/16, cosine, 16384, rng, interface_only=True)
            x,y,_ = p.direction[(p.first_z>0)&(p.first_order>1)].T
            counts[j] += len(x)
            moments[j] -= np.sum(x/np.maximum(np.hypot(x,y),1e-15))
    return fit(mu, counts, moments)


if __name__ == "__main__":
    lines = ["// tools/bake_coat_azimuth.py -- amplitude squared, polar shape",
             "static const float2 coatPhase[16] = {"]
    for i in range(1,17):
        a,b = row(i)
        print(i,a,b,flush=True)
        lines.append(f"  float2({a:.8f},{b:.8f}),")
    path = Path(__file__).resolve().parents[1]/"shaders/lib/coat_phase.hlsli"
    path.write_text("\n".join(lines)+"\n};\n",encoding="ascii")
