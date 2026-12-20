"""Numerical checks for research estimators; GPU A/B uses tools/quality_study.py."""
from pathlib import Path
import sys
import tempfile
import unittest
import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"tools"))
from neural_cache import fit, digest, generate
from quality_study import rms


class QualityStudyTests(unittest.TestCase):
    def test_interlace(self):
        f = np.arange(256,dtype=np.uint32)
        mask = f ^ ((f & 0xaaaaaaaa)<<1)
        np.testing.assert_array_equal(mask[:8],[0,1,6,7,4,5,2,3])
        for pixel in (0,3,15,127):
            self.assertEqual(len(set(pixel ^ mask)),256)

    def test_mutated_reservoir(self):
        # Start with importance-resampled states of mass proportional to t.
        # A symmetric proposal followed by a Metropolis step must preserve
        # both target mass and the corrected integral, also for a black path.
        light = np.array([0.,.01,.25,4.,40.])
        t = 1+light/(.1+light)
        step = np.minimum(1,t[None,:]/t[:,None])/len(t)
        step += np.diag(1-step.sum(1))
        np.testing.assert_allclose(t@step,t)
        ratio = t[:,None]/t[None,:]
        result = (t[:,None]/t.sum()*step*(t.mean()/t[:,None])*ratio*light[None,:]).sum()
        self.assertAlmostEqual(result,light.mean())

    def test_dispersion(self):
        nm = np.array([486.13,587.56,656.27])
        d = 1/nm**2
        n = 1.52+.52*(d-d[1])/(55*(d[0]-d[2]))
        self.assertAlmostEqual(n[1],1.52)
        self.assertAlmostEqual((n[1]-1)/(n[0]-n[2]),55)

    def test_glint_integral(self):
        phase = np.arange(8192)/8192
        for angle in (0,.1,.572):
            d = abs((phase-angle+.5)%1-.5)
            self.assertAlmostEqual((8*np.maximum(0,1-8*d)).mean(),1.)

    def test_flat_slab_direction_jacobian(self):
        # A parallel slab preserves direction and angular density.
        def refract(w, eta):
            xy = w[:2]*eta
            return np.r_[xy,np.sqrt(1-xy@xy)]
        def trace(x,y):
            w = np.array([x,y,1.])
            return refract(refract(w/np.linalg.norm(w),1/1.52),1.52)
        eps = .0005
        jac = np.array([trace(eps,0)[:2],trace(0,eps)[:2]])/eps
        self.assertAlmostEqual(np.linalg.det(jac),1,places=6)

    def test_fit_and_reject_wrong_scene(self):
        x = np.random.default_rng(5).uniform(0,1,(2048,9))
        model = fit(x,x[:,:3],steps=240)
        self.assertLess(model['heldoutRmse'],.4*model['constantRmse'])
        with tempfile.TemporaryDirectory() as d:
            path = Path(d)/'scene.json'
            path.write_text('{}')
            model['sceneHash']=digest(path)
            self.assertIn('cachedRadiance',generate(path,model))
            path.write_text('{"changed":true}')
            with self.assertRaises(ValueError):
                generate(path,model)
            model['sceneHash']=digest(path)
            model['weights'][0][0]=float('nan')
            with self.assertRaises(ValueError):
                generate(path,model)

    def test_chroma(self):
        delta = np.array([1.,1.,1.])
        self.assertEqual(rms(delta-delta.mean()),0.)
        self.assertGreater(rms(np.array([-1.,0,1.])),0.)
