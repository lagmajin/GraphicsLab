import json
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
import numpy as np
from tools.compound_lens import fit, focus, reference, trace, D
from tools.lens_profile import compile_profile


class CompoundTest(unittest.TestCase):
    def test_axis_and_focus(self):
        gap=focus()
        zero=np.zeros((1,2))
        for band in range(3):
            np.testing.assert_allclose(reference(zero,zero,gap,band),zero)
        x,y=trace(zero,np.array([[.0001,0]]),gap,1)
        np.testing.assert_allclose(x+D*y,zero,atol=1e-9)

    def test_reversal(self):
        p=np.array([[.3,-.5]])
        h=np.array([[-.4,.2]])
        gap=focus()
        for band in range(3):
            np.testing.assert_allclose(reference(p,h,gap,band),-reference(-p,-h,gap,band))

    def test_profile_and_heldout(self):
        with TemporaryDirectory() as tmp:
            folder=Path(tmp)
            fit(folder)
            report=json.loads((folder/'fit.json').read_text())
            for metric in ['rmsMilliSlope','p99MilliSlope','rbMilliSlope']:
                self.assertLess(report['20'][metric],report['8'][metric]*.1)
            camera=json.loads((folder/'compound.json').read_text())['camera']
            profile=compile_profile(camera,'aberrations,chromatic')
            self.assertIn('#define LENS_COMPOUND',profile['defines'])
            with self.assertRaises(ValueError):
                compile_profile(dict(camera,focusDistance=1),'all')
            camera['lens']['compound'][0][0]=float('nan')
            with self.assertRaises(ValueError):
                compile_profile(camera,'all')
