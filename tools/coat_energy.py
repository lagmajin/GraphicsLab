"""GGX clear resin at relative IOR 1.5. Integrate both sides independently."""
from pathlib import Path
import numpy as np
from ggx_energy import visible_normals


def interface(rough, mu, eta, samples=32768):
    # eta is incident IOR / transmitted IOR.
    alpha, v, h, z = visible_normals(rough, mu, samples)
    ct = np.sqrt(np.maximum(0, 1 - eta*eta*(1-h*h)))
    f = .5*(((eta*h-ct)/(eta*h+ct))**2 + ((h-eta*ct)/(h+eta*ct))**2)
    f = np.where(ct == 0, 1, f)

    def mask(c):
        c = np.maximum(0, c)
        return 2*c/(c+np.sqrt(alpha**2+(1-alpha**2)*c*c))

    reflected = f*mask(2*h*z-v)
    transmitted = (1-f)*mask(eta*v+(ct-eta*h)*z)
    return np.stack((reflected.mean(1), transmitted.mean(1)), axis=1)


def table():
    t = np.linspace(0, 1, 33)
    u = (np.arange(16384)+.5)/16384
    # Split quadrature at the smooth critical angle on the inside.
    nodes, weights = np.polynomial.legendre.leggauss(32)
    critical = np.sqrt(1-1/2.25)
    for rough in t:
        outside = interface(rough, t*t, 1/1.5)
        avg_r, avg_t = [np.mean(4*u**3*np.interp(u, t, x)) for x in outside.T]
        internal = 0
        for lo, hi in ((0, critical), (critical, 1)):
            mu = lo+(nodes+1)*(hi-lo)/2
            r = interface(rough, mu, 1.5, 8192)[:, 0]
            internal += (hi-lo)*np.dot(weights, mu*r)
        internal = np.clip(internal, 0, 1-avg_t/2.25)
        yield np.column_stack((outside, np.tile([internal, avg_t], (len(t), 1))))


if __name__ == "__main__":
    dest = Path(__file__).resolve().parents[1]/"shaders/lib/coat_energy_table.hlsli"
    lines = ["// tools/coat_energy.py: external R, T, mean internal R, mean external T",
             "static const float4 coatTable[1089] = {"]
    for row in table():
        lines.extend("  float4(" + ",".join(f"{x:.9e}" for x in v) + ")," for v in row)
    dest.write_text("\n".join(lines)+"\n};\n", encoding="ascii")
