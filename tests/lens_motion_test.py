"""Camera trajectory invariants and measured shot selection."""
import math
from pathlib import Path
import sys
import unittest
import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"tools"))
from render_profiled_motion import select


class CameraTests(unittest.TestCase):
    def test_rotation_preserves_lens_basis(self):
        axis = np.array([1.,-3,2])
        length = np.linalg.norm(axis)
        axis /= length
        for t in (0,.2,.5,1):
            theta = math.radians(length)*t*t*(3-2*t)
            sn,cs = math.sin(theta),math.cos(theta)
            basis = np.array([cs*v+sn*np.cross(axis,v)+(1-cs)*axis*(axis@v)
                              for v in np.eye(3)])
            np.testing.assert_allclose(basis@basis.T,np.eye(3),atol=1e-12)
            self.assertAlmostEqual(np.linalg.det(basis),1)

    def test_diopter_rack(self):
        z=3.2
        def radius(distance):
            return 38*(.038/(2*2))*(1/z-1/distance)
        focus=1/(.5/2.4+.5/5.5)
        self.assertAlmostEqual(radius(focus),(radius(2.4)+radius(5.5))/2)

    def test_budget_selects_whole_shot(self):
        def row(name,ms,error):
            return dict(case=name,spp=4,gpuMs=ms,rmse=error,temporal=error)
        rows=[row("center",.1,.01),row("tz",2,.4),row("tzpt0",3,.3),row("tzpt",4,.32)]
        self.assertEqual(select(rows,2)["case"],"tz")
        self.assertEqual(select(rows,4)["case"],"tzpt0")
        self.assertTrue(select(rows,1)["overBudget"])
        with self.assertRaises(ValueError):
            select(rows,float('nan'))
        with self.assertRaises(ValueError):
            select([row("tz",0,.4)],1)
