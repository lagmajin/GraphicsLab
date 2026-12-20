"""Regression tests for bounded EXR writing and frame handoff."""
import io
from pathlib import Path
import struct
import sys
import threading
from types import SimpleNamespace
import unittest

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from exr_stream import ExrWriter, FrameStream


class StreamTests(unittest.TestCase):
    def receiver(self, packets):
        receiver = FrameStream(dict(frames=2, start=29, command=[]), (1, 1, 1, 4))
        receiver.child = SimpleNamespace(stdout=io.BytesIO(packets), stdin=io.BytesIO())
        receiver.shared = bytearray(np.arange(4, dtype="<f4").tobytes())
        return receiver

    def test_handoff_and_last_frame(self):
        receiver = self.receiver(struct.pack("<8I", 0, 29, 16, 2, 1, 30, 16, 2))
        first = receiver.read()
        receiver.shared[:] = bytes(16)
        self.assertEqual(first.sum(), 6)
        self.assertEqual(receiver.read().sum(), 0)
        self.assertEqual(receiver.child.stdin.getvalue(), b"A")

    def test_sync_ack_after_consumption_including_last_frame(self):
        receiver = self.receiver(struct.pack("<8I", 0,29,16,2, 1,30,16,2))
        receiver.sync = True
        receiver.child.wait = lambda: 0
        receiver.started = 0
        receiver.read()
        self.assertEqual(receiver.child.stdin.getvalue(), b"")
        receiver.read()
        self.assertEqual(receiver.child.stdin.getvalue(), b"A")
        receiver.finish()
        self.assertEqual(receiver.child.stdin.getvalue(), b"AA")

    def test_sync_batch_holds_ack_and_handles_partial_tail(self):
        job=dict(frames=5,start=0,command=["--sync-mapped"],syncMapped=True,syncBatch=3)
        r=FrameStream(job,(1,1,1,4))
        packets=b"".join(struct.pack("<4I",i,i,16,5) for i in range(5))
        r.child=SimpleNamespace(stdout=io.BytesIO(packets),stdin=io.BytesIO(),wait=lambda:0)
        r.shared=bytearray(np.ones(4,dtype="<f4").tobytes())
        r.started=0
        self.assertEqual(r.read().sum(),4)
        r.shared[:]=bytes(16)
        self.assertEqual(r.child.stdin.getvalue(),b"AA")
        with self.assertRaises(RuntimeError):
            r.finish()
        self.assertEqual(r.read().sum(),4)
        self.assertEqual(r.read().sum(),4)
        self.assertEqual(r.child.stdin.getvalue(),b"AA")
        self.assertEqual(r.read().sum(),0)
        self.assertEqual(r.read().sum(),0)
        self.assertEqual(r.child.stdin.getvalue(),b"AAAA")
        r.finish()
        self.assertEqual(r.child.stdin.getvalue(),b"AAAAA")

    def test_no_ack_for_bad_frame(self):
        for bad in [b"", b"abc", *(struct.pack("<4I", *words) for words in [
                (1, 29, 16, 2), (0, 30, 16, 2), (0, 29, 32, 2), (0, 29, 16, 1)])]:
            receiver = self.receiver(bad)
            with self.assertRaises(RuntimeError):
                receiver.read()
            self.assertEqual(receiver.child.stdin.getvalue(), b"")

    def test_async_snapshot_and_capacity(self):
        writer = ExrWriter(2)
        self.addCleanup(writer.close)
        gate = threading.Event()
        outputs = {}

        def encode(index, array):
            self.assertTrue(gate.wait(5))
            outputs[index] = float(array.sum())

        pixels = np.ones((2, 3), dtype=np.float32)
        writer.submit(encode, 0, pixels)
        pixels.fill(0)
        gate.set()
        for i in range(1, 6):
            writer.submit(encode, i, pixels)
            self.assertLessEqual(len(writer.pending), 2)
        writer.finish()
        self.assertEqual(outputs[0], 6)
        self.assertEqual(outputs[5], 0)
        self.assertEqual(len(outputs), 6)

    def test_disk_error_surfaces_on_drain_or_reuse(self):
        def fail(*args):
            raise OSError("full")

        for drain in (True, False):
            writer = ExrWriter(1)
            self.addCleanup(writer.close)
            writer.submit(fail, "bad", np.zeros(1))
            with self.assertRaisesRegex(OSError, "full"):
                if drain:
                    writer.finish()
                else:
                    writer.submit(fail, "next", np.zeros(1))
