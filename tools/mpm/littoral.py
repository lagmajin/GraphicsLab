"""Conservative surface bedload between MPM sections, in SI units."""
import numpy as np
from scipy.ndimage import gaussian_filter


class Littoral:
    def __init__(self, shape, spacing, alongshore=True):
        self.alongshore = alongshore
        self.change = np.zeros(shape, dtype=np.float64)
        self.dx = spacing
        y, x = np.indices(shape)
        edge = np.minimum(19-abs(x-shape[1]//2)*spacing, 5.6-abs(y-shape[0]//2)*spacing)
        self.window = np.clip(edge/1.2, 0, 1)
        self.runoff = np.zeros_like(self.change)
        self.film = None
        self.crossings = 0.

    def step(self, water, depth, bed, dt, film):
        # Entrained fines follow the horizontal current. The separate MPM
        # transects describe bulk motion beneath this mobile surface veneer.
        u, v = water[..., 3], water[..., 4]
        speed = np.hypot(u, v)
        wet = np.clip(depth/.08, 0, 1)*np.clip((1.35-depth)/.85, 0, 1)
        mobility = wet*np.clip((speed-.19)/.87, 0, 1)**2
        load = gaussian_filter(mobility, 1.25)
        # Backwash concentrates in depressions. Limit pickup where the
        # mobile layer thins, and fade it as the stream reaches deeper water.
        hollow = gaussian_filter(bed, (1, 5))-bed
        return_flow = np.clip((-v-.18)/.95, 0, 1)**2
        drain = gaussian_filter(return_flow*wet, .85)*np.clip(1+135*hollow,.25,2.6)
        drain *= np.clip(1+self.change/.035,0,1)
        # The falling film supplies a shallow runoff layer above the wet grid.
        # Route that supply along the local fall line, sharing each face flux.
        if self.film is not None:
            self.runoff += np.maximum(0., self.film-film)*self.window
        self.film = film.copy()
        self.runoff *= np.exp(-dt*.62)
        lateral = np.clip(-np.diff(gaussian_filter(bed,.6),axis=1)/self.dx*9,-1,1)
        if not self.alongshore:
            lateral.fill(0)
        diversion = lateral*np.where(lateral>0,self.runoff[:,:-1],self.runoff[:,1:])
        down = self.runoff[1:,:]
        runoff_delta = np.zeros_like(self.runoff)
        runoff_delta[:,:-1] -= diversion
        runoff_delta[:,1:] += diversion
        runoff_delta[:-1,:] += down
        runoff_delta[1:,:] -= down
        self.runoff += runoff_delta*(dt*.96/self.dx)
        scour = np.clip((self.runoff-.16)/.95,0,1)**2*np.clip(1+self.change/.035,0,1)
        scour *= np.clip((.65-depth)/.48,0,1)
        # Concentrated runoff carries more sediment than diffuse sheet flow.
        concentration = self.runoff - gaussian_filter(self.runoff, (1, 4))
        scour *= np.clip(.48+3*concentration,.08,2)
        delta = np.zeros_like(self.change)
        for axis, flow, factor in [(1,u,1.), (0,v,.24)]:
            if axis == 1 and not self.alongshore:
                continue
            left = (slice(None),slice(None,-1)) if axis else (slice(None,-1),slice(None))
            right = (slice(None),slice(1,None)) if axis else (slice(1,None),slice(None))
            current = gaussian_filter(flow, 1.1)
            face = .5*(current[left]+current[right])
            # Down-gradient relaxation limits steep banks. One signed flux per face.
            slope = (bed[right]-bed[left])/self.dx
            flux = .5*(load[left]+load[right])*(factor*np.tanh(face)-1.8*slope)
            if axis == 0:
                flux -= .81*.5*(drain[left]+drain[right]) + .67*scour[right]
            else:
                flux += .12*lateral*np.where(lateral>0,scour[left],scour[right])
            flux *= np.minimum(self.window[left],self.window[right])
            flux *= .014*dt/self.dx
            delta[left] -= flux
            delta[right] += flux
            if axis == 1:
                self.crossings += np.abs(flux).sum()*self.dx**2
        # Smooth face divergence at the grid scale. Reflected boundaries
        # conserve the integral; the control keeps columns independent.
        self.change += gaussian_filter(delta, (.72, .72 if self.alongshore else 0.))
