import unittest
import numpy as np


class CoatSamplingTest(unittest.TestCase):
    def test_polar_inverse_and_jacobian(self):
        u = (np.arange(16384)+.5)/16384
        t = np.sqrt(u)
        for rough in [.065,.25,.5,.65,1]:
            c = 1+.6/rough**2
            mu = t/(t+c*(1-t))
            d = 1+(c-1)*mu
            np.testing.assert_allclose((c*mu/d)**2,u)
            pdf = 2*c*c*mu/d**3
            derivative = c/(2*t*(t+c*(1-t))**2)
            np.testing.assert_allclose(pdf*derivative,1)

    def test_phase_moments_and_jacobian(self):
        theta = np.arange(65536)*2*np.pi/65536
        for q in [0,.2,.75,.95,.99]:
            z = np.exp(1j*theta)
            w = (z-q)/(1-q*z)
            x = (1+q*q)*np.cos(theta)-2*q
            y = (1-q*q)*np.sin(theta)
            np.testing.assert_allclose((x+1j*y)/np.hypot(x,y),w,atol=1e-10)
            for k in [1,2,3]:
                self.assertAlmostEqual((w**k).mean().real,(-q)**k)
            density = (1-q*q)/(1+q*q+2*q*w.real)
            np.testing.assert_allclose(density*(1-q*q)/abs(1-q*z)**2,1)
