"""Queue timing and packed readback validation without a GPU."""
import io
import json
import tempfile
from pathlib import Path
import struct
import sys
from types import SimpleNamespace
import unittest

import numpy as np
sys.path.insert(0, str(Path(__file__).resolve().parents[1]/"tools"))
from benchmark_exr import overlap, handoff_stats, queue_report
from exr_stream import FrameStream


class CopyTests(unittest.TestCase):
    def test_handoff_checks_sequence_and_timing(self):
        rows = [dict(frame=i, slot_wait_ms=1.25, receiver_wait_ms=2, fence_wait_ms=3, host_copy_ms=0)
                for i in (7,8)]
        self.assertEqual(handoff_stats(rows,7,2)["slot_wait_ms"],2.5)
        with self.assertRaises(ValueError):
            handoff_stats(rows,8,2)
        rows[1]["receiver_wait_ms"] = float("nan")
        with self.assertRaises(ValueError):
            handoff_stats(rows,7,2)

    def test_report_joins_per_frame_and_summary_waits(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            (d/"raw").mkdir()
            (d/"raw/frame_000007.exr").touch()
            meta = dict(scene="mock", start=7, frames=1, width=2, height=2,
                        samples=4, seed=317, exrHalf=True, exrCopyQueue=True,
                        exrCompression="piz", exrWorkers=1, sequenceProcessMs=5)
            (d/"measurement.json").write_text("{}")
            (d/"sequence.json").write_text('{"readbackBytesPerFrame":28}')
            (d/"frame_handoff.csv").write_text(
                "frame,slot_wait_ms,receiver_wait_ms,fence_wait_ms,host_copy_ms\n7,0,0,2,1\n")
            for mode in (False,True):
                meta["exrPipeline"] = mode
                (d/"run.json").write_text(json.dumps(meta))
                if mode:
                    (d/"frame_publisher.csv").write_text(
                        "frames,slots,stalls,blocked_ms\n1,3,0,0\n")
                row = queue_report(d,d)
                self.assertEqual(row["host_copy_ms"],1)
                self.assertEqual(row["blockedMs"],0 if mode else None)
            meta["exrNoPresent"] = True
            (d/"run.json").write_text(json.dumps(meta))
            with self.assertRaisesRegex(ValueError, "skip presentation"):
                queue_report(d,d)
            (d/"frame_publisher.csv").write_text(
                "frames,slots,stalls,blocked_ms,skipped_presents\n1,3,0,0,1\n")
            self.assertTrue(queue_report(d,d)["noPresent"])
            (d/"frame_publisher.csv").write_text("frames,slots,stalls,blocked_ms,skipped_presents\n1,3,1,5,1\n")
            with self.assertRaisesRegex(ValueError, "totals"):
                queue_report(d,d)

    def test_overlap_clips_both_ends_and_excludes_last(self):
        draws = [dict(frame=i, total_ms=4) for i in range(3)]
        rows = [dict(frame=i, draw_start_ms=i*10, copy_start_ms=a, copy_end_ms=b)
                for i,(a,b) in enumerate([(9,11),(22,28),(36,58)])]
        result = overlap(draws, rows)
        self.assertEqual(result["copyMedianMs"], 6)
        self.assertEqual(result["overlapPct"], 100*3/8)
        self.assertEqual(result["intervalMedianMs"], 10)
        rows[0]["frame"] = 9
        with self.assertRaises(ValueError):
            overlap(draws, rows)

    def test_single_and_empty(self):
        self.assertIsNone(overlap([dict(frame=3,total_ms=1)],
                                  [dict(frame=3,draw_start_ms=0,copy_start_ms=1,
                                        copy_end_ms=3)])["overlapPct"])
        with self.assertRaises(ValueError):
            overlap([], [])

    def test_shared_pair_release_and_wrap(self):
        job = dict(command=[], frames=5, start=7, workers=1, half=True, gpuCheck=True)
        stream = FrameStream(job, (1,1,2,4), borrow=True)
        packets = b"".join(struct.pack("<4I",i,7+i,stream.size,5) for i in range(5))
        stream.child = SimpleNamespace(stdout=io.BytesIO(packets), stdin=io.BytesIO())
        stream.shared = bytearray(2*stream.size)
        prev = None
        for i in range(5):
            slot = i % 2 * stream.size
            struct.pack_into("<6eI", stream.shared, slot, *([i]*6), 0x48414c46)
            color, marker, aux = stream.read()
            self.assertTrue(np.shares_memory(color, np.frombuffer(stream.shared,dtype="<f2")))
            self.assertIsNone(marker)
            self.assertIsNone(aux)
            self.assertTrue((color == i).all())
            if i:
                self.assertTrue((prev == i-1).all())
            prev = color
            stream.release()
            self.assertEqual(stream.child.stdin.getvalue(), b"A"*min(i,3))

    def test_triple_wrap_and_ordered_release(self):
        from exr_stream import ExrWriter
        from threading import Event
        job = dict(command=["--exr-pipeline"], frames=17, start=7, workers=2, half=True, gpuCheck=True)
        stream = FrameStream(job, (1,1,2,4), borrow=True)
        self.assertEqual(stream.command[-1], "--exr-triple")
        packets = b"".join(struct.pack("<4I",i,7+i,stream.size,17) for i in range(17))
        stream.child = SimpleNamespace(stdout=io.BytesIO(packets), stdin=io.BytesIO())
        stream.shared = bytearray(3*stream.size)
        second = Event()
        def check(i, image):
            if i == 0:
                self.assertTrue(second.wait(5))
            self.assertTrue((image == i).all())
            if i == 1:
                second.set()
        writer = ExrWriter(2)
        self.addCleanup(writer.close)
        for i in range(17):
            struct.pack_into("<6eI", stream.shared, (i%3)*stream.size, *([i]*6), 0x48414c46)
            color, _, _ = stream.read()
            self.assertTrue(np.shares_memory(color, np.frombuffer(stream.shared,dtype="<f2")))
            writer.submit(check, i, color, owned=True)
            stream.release()
            self.assertEqual(stream.child.stdin.getvalue(), b"A"*min(max(i-1,0),14))
        writer.finish()

    def test_no_borrow_with_concurrent_workers_or_guides(self):
        job = dict(command=[], frames=2, start=0, workers=2, half=True, gpuCheck=True)
        with self.assertRaises(ValueError):
            FrameStream(job, (1,1,2,4), borrow=True)
        job["workers"] = 1
        with self.assertRaises(ValueError):
            FrameStream(job, (2,1,2,4), borrow=True)

    def test_group_tail_and_aux(self):
        stream = FrameStream(dict(command=[], frames=1, start=5, half=True, gpuCheck=True),
                             (2,1,513,4), variance=True)
        self.assertEqual(stream.checks, 2)
        color = np.arange(514*3, dtype="<f2").reshape(3,-1)
        variance = np.full(513, -1.0625, dtype="<f4")
        aux = np.arange(513*4,dtype="<f4")
        for last in (0, 1, 0x48414c46):
            payload = color.tobytes()+variance.tobytes()+struct.pack("<II",0x48414c46,last)+aux.tobytes()
            self.assertEqual(len(payload), stream.size)
            stream.shared = payload
            stream.child = SimpleNamespace(stdout=io.BytesIO(struct.pack("<4I",0,5,len(payload),1)))
            if last != 0x48414c46:
                with self.assertRaisesRegex(ValueError,"overflow"):
                    stream.read()
                self.assertEqual(stream.index, 0)
            else:
                rgb, marker, planes = stream.read()
                np.testing.assert_array_equal(rgb[:,0],color[:,:513])
                np.testing.assert_array_equal(marker[0],variance)
                np.testing.assert_array_equal(planes[1].ravel(),aux)
