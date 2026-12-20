"""Bake height-correlated GGX clearcoat (IOR 1.5) for the GPU."""
import argparse
from pathlib import Path
import numpy as np
from coat_walk import walk
from ggx_energy import visible_normals

GRID = np.linspace(0, 1, 33)
ROUGH = np.arange(1,17)/16


def single(rough, mu, samples=32768):
    # VNDF proposal includes G1(view). Integrate G2(view,light)/G1(view)
    # using the height-correlated joint Smith masking function.
    alpha, v, h, z = visible_normals(rough, mu, samples)
    l = np.maximum(0, 2*h*z-v)
    def root(c):
        return np.sqrt(alpha**2+(1-alpha**2)*c*c)
    weight = l*(v+root(v))/(l*root(v)+v*root(l))
    ct = np.sqrt(1-(1-h*h)/2.25)
    f = .5*(((h-1.5*ct)/(h+1.5*ct))**2+((1.5*h-ct)/(1.5*h+ct))**2)
    return (weight*f).mean(axis=1)


def average(values):
    # Integrate the piecewise linear interpolant against 4 t^3 dt, t=sqrt(mu).
    x, w = np.polynomial.legendre.leggauss(3)
    u = GRID[:-1,None]+(1+x)/64
    return np.sum(4*u**3*w*np.interp(u, GRID, values))/64


def row(index, samples, seed):
    rough = ROUGH[index]
    mu = np.maximum(1e-5, GRID**2)
    first = single(rough,mu)
    multi = np.zeros_like(mu)
    for j, cosine in enumerate(mu):
        rng = np.random.default_rng([seed,index,j])
        for k in range(0,samples,16384):
            p = walk(rough, cosine, min(16384,samples-k), rng, interface_only=True)
            multi[j] += np.count_nonzero((p.first_z>0) & (p.first_order>1))
    multi /= samples
    transmission = 1-first-multi
    if transmission.min()<0:
        raise ValueError("Insufficient precision at grazing incidence")
    # Reciprocity determines mean escape for a diffuse substrate.
    return np.column_stack((transmission,multi,np.full(33,average(multi)),
                            np.full(33,1-average(transmission)/2.25)))


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples",type=int,default=65536)
    parser.add_argument("--seed",type=int,default=8191)
    parser.add_argument("--output",type=Path,default=Path(__file__).resolve().parents[1]/"shaders/lib/coat_walk_table.hlsli")
    args=parser.parse_args()
    if args.samples<1:
        parser.error("Need positive sample count")
    lines=[f"// tools/bake_coat_walk.py --samples {args.samples} --seed {args.seed}",
           "// T, multiple reflection, mean multiple reflection, internal reflectance.",
           "static const float4 walkTable[528] = {"]
    for i in range(len(ROUGH)):
        data = row(i,args.samples,args.seed)
        lines.extend("  float4("+",".join(f"{x:.9e}" for x in v)+")," for v in data)
        print(ROUGH[i],data[0,2:],flush=True)
    args.output.write_text("\n".join(lines)+"\n};\n",encoding="ascii")


if __name__=="__main__":
    main()
