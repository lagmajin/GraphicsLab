"""Coverage and timestamp invariants for product-budget experiments."""
from pathlib import Path
from tempfile import TemporaryDirectory
import sys
import unittest

import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"tools"))
from check_product_sampling import gpu_summary


class TileTests(unittest.TestCase):
    def test_strata_cover_partial_tiles(self):
        for size in (4,8,16):
            step=size//4
            for w,h in [(1,1),(size,size),(3,size-1),(size-1,1)]:
                covered=set()
                for frame in range(step*step):
                    x=min(frame%step,w-1)
                    y=min(frame//step,h-1)
                    taps={(i,j) for i in range(x,w,step) for j in range(y,h,step)}
                    self.assertTrue(1<=len(taps)<=16)
                    covered.update(taps)
                self.assertEqual(len(covered),w*h)

    def test_gpu_timing(self):
        with TemporaryDirectory() as directory:
            folder=Path(directory)
            csv=folder/"frame_gpu.csv"
            header="frame,setup_ms,main_ms,total_ms\n"
            csv.write_text(header+"9,1,2,3\n10,2,4,6\n")
            metadata={"start":9,"frames":2}
            np.testing.assert_allclose(gpu_summary(folder,metadata),[1.5,3,4.5,5.85])
            for bad in ["10,1,2,8","9,1,2,3","10,1,-1,0","10,1,nan,nan"]:
                csv.write_text(header+"9,1,2,3\n"+bad+"\n")
                with self.assertRaises(ValueError):
                    gpu_summary(folder,metadata)
