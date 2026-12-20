import unittest
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import numpy as np
from tools.focus_lens import calibrate, gap, paraxial
from tools.lens_profile import compile_profile


class FocusLensTest(unittest.TestCase):
    def test_catalog(self):
        m=paraxial()
        self.assertAlmostEqual(np.linalg.det(m),1.,places=7)
        self.assertLess(abs(-1/m[1,0]-100),.1)
        self.assertLess(abs(gap(0)-97.1),.1)
        self.assertGreater(gap(2),gap(1))
        for q in [0,.5,1,1.75,2]:
            x,s=m @ [gap(q),1.]
            self.assertAlmostEqual(s+.001*q*x,0.,places=10)

    def test_profile(self):
        with TemporaryDirectory() as tmp:
            out=Path(tmp)
            report=calibrate(out)
            for row in report['validation']:
                self.assertLess(row['dynamic'],.001)
                self.assertLess(row['dynamicRB'],row['frozenRB']*.2)
            cam=json.loads((out/'focus.json').read_text())['camera']
            cfg=compile_profile(cam,'aberrations,chromatic')
            self.assertIn('#define LENS_FOCUS_POLY',cfg['defines'])
            for bad in [dict(focusDistance=.4),dict(fNumber=5),dict(move=dict(focusDistance=.2)),
                        dict(move=dict(focalLengthMm=90))]:
                with self.assertRaises(ValueError):
                    compile_profile(dict(cam,**bad),'all')
            cam['lens']['focusPolynomial'][1][2][0]=float('inf')
            with self.assertRaises(ValueError):
                compile_profile(cam,'all')
