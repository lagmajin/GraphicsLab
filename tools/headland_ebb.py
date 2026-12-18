"""30 Hz secondary surface and draining rock film from a matched FLIP cache."""
import argparse
from pathlib import Path

import cv2 as cv
import numpy as np

DX = .085


def sat(x):
    return np.clip(x, 0, 1)


def solve(cache, frames, chop=False, local=False):
    data = np.memmap(cache/'sea.bin', dtype='<f4').reshape(-1, 1843200)
    walls = np.memmap(cache/'wall.bin', dtype='<f4').reshape(-1, 3, 122, 162)
    if not 0 < frames <= min(len(data), len(walls)):
        raise ValueError('Incomplete FLIP cache')
    cells = data[:frames, :921600].reshape(frames, 240, 320, 12)
    bed = cells[0, :, :, 0].copy()
    gy, gx = np.gradient(bed, DX)
    slope = np.hypot(gx, gy)
    y, x = np.indices(bed.shape, np.float32)
    zero = np.zeros_like(bed)
    eta, speed, film, pressure = (zero.copy() for _ in range(4))
    energy = zero.copy()
    if local:
        chop = True
        coat, pocket, ripple_h, ripple_v = (zero.copy() for _ in range(4))
        ux, uy = zero[:, 1:].copy(), zero[1:].copy()
    retained = zero.copy()
    previous = cells[0, :, :, 1] - bed
    for i, field in enumerate(cells):
        depth = np.maximum(0, field[:, :, 1]-bed)
        # Retain a thin fraction of a receding column. Advect downhill
        # with conservative upwind fluxes; submerged cells collect runoff.
        falling = sat((previous-depth)/.064)
        # Store run-up temporarily in cracks; a draining pool continues
        # feeding the same downhill path after bulk water has receded.
        exposed = sat((.26-depth)/.21)*sat((bed+.28)/.4)
        retained = np.minimum(.047, retained+.024*falling*sat(previous/.04)*exposed)
        retained *= sat((.35-depth)/.18)
        release = retained*(.04+.065*sat(slope))
        film += release
        retained -= release
        film *= .984*sat((.18-depth)/.15)
        film = np.minimum(.038, film)
        if local:
            # A thin attached layer with inertia. Store a fraction of each
            # receding column in crevices, advect released water downslope.
            # This is one-way coupling, not extra mass in the FLIP tank.
            exposed_band = sat((bed+.14)/.38)*sat((.6-depth)/.4)
            captured = np.minimum(.032, .12*np.maximum(0, previous-depth))
            pocket = np.minimum(.065, pocket+captured*exposed_band)
            outflow = pocket*(.033+.042*sat(slope))
            pocket -= outflow
            coat += outflow
            coat *= .992*sat((.52-depth)/.32)
            # CFL bound: each donor loses at most 4*1.48/(90*DX).
            for _ in range(3):
                level = bed+coat
                for axis, vel in ((1, ux), (0, uy)):
                    grad = np.diff(level, axis=axis)/DX
                    vel *= .947
                    vel -= (9.81/90)*grad/np.sqrt(1+grad**2)
                    np.clip(vel, -1.48, 1.48, out=vel)
                fx = ux*np.where(ux>0, coat[:, :-1], coat[:, 1:])/(90*DX)
                fy = uy*np.where(uy>0, coat[:-1], coat[1:])/(90*DX)
                coat[:, :-1] -= fx
                coat[:, 1:] += fx
                coat[:-1] -= fy
                coat[1:] += fy
            if coat.min() < -1e-6:
                raise ValueError('negative cascade mass')
        previous = depth
        for _ in range(2):
            level = bed+film
            du = np.diff(level, axis=1)/DX
            dv = np.diff(level, axis=0)/DX
            # Maximum outgoing Courant sum is 4*1.15/(60*.085) < 1.
            u = -1.15*np.tanh(du*1.4)
            v = -1.15*np.tanh(dv*1.4)
            fx = u*np.where(u>0, film[:, :-1], film[:, 1:])/(60*DX)
            fy = v*np.where(v>0, film[:-1], film[1:])/(60*DX)
            film[:, :-1] -= fx
            film[:, 1:] += fx
            film[:-1] -= fy
            film[1:] += fy
        # Trace downhill discharge, not stagnant puddles, for surface sheen.
        moving = film*sat(.17+1.1*slope)
        # Only pressure rises launch short outgoing disturbances. Subtract
        # the local wet mean so a stationary wall cannot pump the sea level.
        p = np.max(walls[i], axis=0)
        p = cv.remap(p, 1+(x-.5)*.5, 1+(y-.5)*.5, cv.INTER_LINEAR)
        p = cv.GaussianBlur(p, (0, 0), 1.35)
        wet = sat((depth-.018)/.12)
        impulse = sat((p-pressure)/2200)*sat(slope*1.8)*wet if i else zero
        pressure = p
        blur = lambda a: cv.GaussianBlur(a, (0, 0), 2.3)
        speed += .86*(impulse-wet*blur(impulse)/np.maximum(.001, blur(wet)))
        # Divergence of c^2 grad(eta), no flux through dry faces. c <= 2.1 m/s.
        c2 = np.minimum(4.41, 9.81*depth)*wet
        cx = np.minimum(c2[:, 1:], c2[:, :-1])
        cy = np.minimum(c2[1:], c2[:-1])
        for _ in range(2):
            fx = cx*np.diff(eta, axis=1)/(60*DX*DX)
            fy = cy*np.diff(eta, axis=0)/(60*DX*DX)
            speed[:, :-1] += fx
            speed[:, 1:] -= fx
            speed[:-1] += fy
            speed[1:] -= fy
            speed *= .958*wet
            eta = (eta+speed/60)*wet
        # Continuous foam-cap height in metres, carried by the same pair
        # of alternating flow maps as the shader. The fourth lane stores
        # neighbourhood thickness for shading the cavities between ridges.
        def clumps(offset):
            u = (x-160)*DX-field[:, :, offset]
            v = (y-120)*DX-field[:, :, offset+1]
            return sat(.52+.21*np.sin(14*u+7*v+np.sin(11*v))+
                       .19*np.sin(18*v-5*u)+.16*np.sin(25*u-12*v))
        w = .5-.5*np.cos(2*np.pi*i/24)
        clump = (1-w)*clumps(10)+w*clumps(8)
        gas = sat(field[:, :, 5]*1.55+field[:, :, 7]*.65)
        foam = sat((field[:, :, 4]-.16)*1.36)*(.24+.76*gas)
        cap = foam*sat((depth-.012)/.13)*(.004+.137*clump**2.5)
        cap = cv.GaussianBlur(cap, (3, 3), .48)*wet
        surface = .055*np.tanh(eta/.055)
        if chop:
            # Short gravity waves carried by the local current. The two
            # flow maps overlap as one resets. No forcing in still clear water.
            vx, vy = field[:, :, 2], field[:, :, 3]
            strain = np.gradient(vx, DX, axis=1)+np.gradient(vy, DX, axis=0)
            curl = np.gradient(vy, DX, axis=1)-np.gradient(vx, DX, axis=0)
            excitation = sat(.13*np.abs(strain)+.10*np.abs(curl)+.19*np.hypot(vx, vy)+.61*foam)
            energy = .78*energy+.22*cv.GaussianBlur(excitation, (0, 0), 1.45)
            envelope = wet*sat(depth/.25)*energy
            packets = zero.copy()
            for j, (length, angle) in enumerate(((1.28, .33), (.92, 2.48), (.73, 1.67),
                                                  (.61, -.72), (.52, -2.9), (.43, 1.08))):
                k = 2*np.pi/length
                kx, ky = k*np.cos(angle), k*np.sin(angle)
                phase = (kx*x+ky*y)*DX - np.sqrt(9.81*k)*i/30 + 2.39*j
                def carrier(idx):
                    return np.sin(phase-.65*(kx*field[:, :, idx]+ky*field[:, :, idx+1]))
                packets += (.042-.0048*j)*((1-w)*carrier(10)+w*carrier(8))
            ripple = .094*np.tanh(packets/.084)*envelope
            surface += ripple
            # Lift only the aerated leading folds, keeping troughs clear.
            cap += .034*foam*sat(ripple/.035)*wet
            if local:
                # Transport a short-wave residual with the current. Spatially
                # high-pass the velocity convergence to avoid raising mean sea level.
                u = cv.GaussianBlur(vx, (0, 0), 1.05)
                v = cv.GaussianBlur(vy, (0, 0), 1.05)
                mx, my = x-np.clip(u,-3,3)/(30*DX), y-np.clip(v,-3,3)/(30*DX)
                ripple_h = cv.remap(ripple_h, mx, my, cv.INTER_LINEAR)
                ripple_v = cv.remap(ripple_v, mx, my, cv.INTER_LINEAR)
                div = np.gradient(u, DX, axis=1)+np.gradient(v, DX, axis=0)
                source = np.tanh((blur(div)-div)*.24)
                ripple_v += .28*source*wet
                for _ in range(2):
                    ripple_v += (1.35**2/(60*DX*DX))*cv.Laplacian(ripple_h, cv.CV_32F)
                    ripple_v *= .936*wet
                    ripple_h = (ripple_h+ripple_v/60)*wet
                roll = .09*np.tanh(ripple_h/.09)*sat(depth/.32)
                surface += roll-.48*ripple
                cap += .044*sat(roll/.048)*sat(foam+.32)*wet
                # Direct run-up continues to feed the lip while the column
                # is still present. The pocket alone only releases on ebb.
                supply = sat(depth/.09)*sat((.74-depth)/.43)*sat((bed+.1)/.36)
                moving = np.minimum(.04,.42*moving+(coat+.004*supply)*sat(.23+slope))
        result = np.stack((surface, moving, cap,
                           cv.GaussianBlur(cap, (0, 0), 1.65)), axis=2)
        if not np.isfinite(result).all() or film.min() < -1e-6:
            raise ValueError(f'Invalid secondary field at frame {i}')
        yield result.astype('<f4')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('cache', type=Path)
    parser.add_argument('out', type=Path)
    parser.add_argument('frames', type=int)
    parser.add_argument('--chop', action='store_true')
    parser.add_argument('--local', action='store_true')
    args = parser.parse_args()
    fields = solve(args.cache, args.frames, args.chop, args.local)
    first = next(fields)
    with args.out.open('xb') as stream:
        first.tofile(stream)
        for frame in fields:
            frame.tofile(stream)
