"""Invariants of Wave proposal exchange, record allocation and diagnostics."""
import sys
from pathlib import Path
import unittest
import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"tools"))
from tempfile import TemporaryDirectory
from unittest.mock import patch
from check_wavefront import block_means, queue_counts, compare_images, timing, proposal_counts


class WavefrontTests(unittest.TestCase):
    def test_donor_permutation(self):
        # Reverse the k bits then use Gray coding in the wave's index space.
        for width in [4,8,16,32,64,128]:
            bits = width.bit_length()-1
            donors=[]
            for k in range(min(width,16)):
                high = int(f"{k:0{bits}b}"[::-1],2)
                src = np.arange(width) ^ high ^ (high>>1)
                np.testing.assert_array_equal(np.sort(src),np.arange(width))
                donors.append(src)
            for lane, peers in enumerate(np.transpose(donors)):
                self.assertEqual(lane,peers[0])
                self.assertEqual(len(set(peers)),len(peers))

    def test_bands_and_opposing_allocations(self):
        for width,height,spp,rows in [(3,7,4,3),(13,9,7,8),(31,19,1,1),(6,5,3,5)]:
            capacity=width*rows*spp
            for top in range(0,height,rows):
                stride=min(height-top,rows)*width
                # Simulate the strided trace draw including the short final band.
                jobs=stride*spp
                scheduled=[j for lane in range(stride) for j in range(lane,jobs,stride)]
                self.assertEqual(sorted(scheduled),list(range(jobs)))
                for diffuse in (0,1,jobs//2,jobs-1,jobs):
                    records=[j if j<diffuse else capacity-1-(j-diffuse) for j in scheduled]
                    self.assertEqual(len(set(records)),jobs)
                    self.assertTrue(min(records)>=0 and max(records)<capacity)

    def test_proposal_generation_cost(self):
        full=np.array([[[32,96,0]]],dtype=float)
        self.assertEqual(proposal_counts([full],4),
                         dict(requested=128,generated=32,shared=96,fallback=0,generation_saved_pct=75))
        sparse=np.array([[[32,0,96]]],dtype=float)
        self.assertEqual(proposal_counts([sparse],4)["generation_saved_pct"],0)
        self.assertEqual(proposal_counts([sparse,full],4)["generated"],160)
        with self.assertRaises(ValueError):
            proposal_counts([sparse],3)
        with self.assertRaises(ValueError):
            proposal_counts([full*.01],4)

    def test_per_band_counters(self):
        frame=np.array([[[1,0,1]],[[0,1,0]],[[1,1,0]]],dtype=float)
        counts=queue_counts([frame],1,2,"paths",2)
        self.assertEqual(counts,dict(left=2,right=2,inline_fallback=1))
        with self.assertRaises(ValueError):
            queue_counts([frame],1,2,"paths")
        with self.assertRaises(ValueError):
            queue_counts([frame],2,2,"paths",2)
        with self.assertRaises(ValueError):
            queue_counts([frame],1,1,"paths",2)
        queue_counts([frame],1,1,"shadows",2)
        frame[0,0,0]=np.nan
        with self.assertRaises(ValueError):
            queue_counts([frame],1,2,"paths",2)

    def test_isolated_difference_is_visible_without_double_counting_channels(self):
        a=np.ones((4,5,3),dtype=np.float32)
        b=a.copy()
        b[2,3]=[1.5,2,1]
        with patch("check_wavefront.read",side_effect=[a,a,b,a]):
            row=compare_images(["x","y"],["a","b"],a)
        self.assertEqual(row["paired_above_001"],1)
        self.assertEqual((row["peak_frame_offset"],row["peak_x"],row["peak_y"]),(1,3,2))
        self.assertEqual(row["paired_max"],1.)
        self.assertAlmostEqual(row["reference_rmse"],np.sqrt(1.25/120))
        self.assertAlmostEqual(row["temporal_rms"],np.sqrt(1.25/120))

    def test_pass_timing_is_nested_in_main(self):
        with TemporaryDirectory() as tmp:
            root=Path(tmp)
            meta=dict(start=3,frames=1)
            header="frame,setup_ms,main_ms,total_ms,trace_ms,resolve_ms\n"
            path=root/"frame_gpu.csv"
            path.write_text(header+"3,1,2,3,1.5,0.5")
            self.assertEqual(timing(root,meta)["gpu_ms"],3)
            capture=root/"frame_capture_gpu.csv"
            capture.write_text(header+"3,1,5,6,1,2")
            replay=timing(root,dict(meta,gpuReplay=True))
            self.assertEqual((replay["gpu_ms"],replay["capture_ms"]),(3,6))
            capture.write_text(header+"2,1,5,6,1,2")
            with self.assertRaises(ValueError):
                timing(root,dict(meta,gpuReplay=True))
            for sample in ("3,1,2,3,1.5,0.6","3,1,2,3,nan,0","4,1,2,3,0,0"):
                path.write_text(header+sample)
                with self.assertRaises(ValueError):
                    timing(root,meta)

    def test_block_correlation_metric(self):
        grid=np.indices((8,8)).sum(axis=0)%2
        alternating=(grid*2-1)[...,None]
        aligned=np.repeat(np.repeat(grid[:2,:2]*2-1,4,axis=0),4,axis=1)[...,None]
        self.assertEqual(np.mean(alternating**2),np.mean(aligned**2))
        self.assertEqual(np.mean(block_means(alternating)**2),0)
        self.assertEqual(np.mean(block_means(aligned)**2),1)
