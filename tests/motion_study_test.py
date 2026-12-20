"""Test the paired-reference temporal metric independently of GPU availability."""
from pathlib import Path
import sys
import unittest
import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'tools'))
from motion_study import errors, mse, validate


class MotionTests(unittest.TestCase):
    def test_motion_removal(self):
        x = np.eye(4)
        err, noise = errors(x,x,x)
        self.assertGreater(mse(np.diff(x,axis=0)),0)
        self.assertEqual(mse(np.diff(err,axis=0)),0)
        self.assertEqual(mse(noise),0)

    def test_signed_temporal_estimator(self):
        x = np.ones(4)
        a = np.arange(4.)
        b = 2-a
        diff, noise = errors(x,a,b)
        delta = mse(np.diff(diff))-mse(np.diff(noise))
        self.assertLess(delta,0)
        self.assertAlmostEqual(delta,np.mean(np.diff(x-a)*np.diff(x-b)))

    def test_matching_camera_and_independent_streams(self):
        meta=dict(scene='x',start=7,frames=4,width=384,height=216,fps=24,
                  integrator='mis',seed=317,samples=4,cameraShutter=False)
        a=dict(meta,seed=631,cameraShutter=True,samples=32)
        b=dict(a,seed=1297)
        validate(meta,a,b)
        for change in (dict(start=0),dict(seed=317),dict(seed=631),dict(cameraShutter=False)):
            with self.assertRaises(ValueError):
                validate(meta,a,dict(b,**change))
