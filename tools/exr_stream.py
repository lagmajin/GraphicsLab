"""Bounded DX12 readback / ordered processing / parallel EXR encoding."""
from collections import deque
from concurrent.futures import ThreadPoolExecutor
import mmap
import struct
import subprocess
import time
import uuid

import numpy as np


class FrameStream:
    def __init__(self, job, shape, variance=False, borrow=False):
        self.shape = shape
        self.sync = bool(job.get("syncMapped"))
        self.batch = int(job.get("syncBatch",1))
        if not 1 <= self.batch <= 32 or (not self.sync and self.batch != 1):
            raise ValueError("Invalid synchronous batch size")
        from collections import deque
        self.pending = deque()
        if self.sync and (borrow or job.get("half") or "--sync-mapped" not in job["command"]):
            raise ValueError("Invalid synchronous EXR job")
        self.half = job.get("half", False)
        self.variance = variance
        pixels = shape[1]*shape[2]
        self.pitch = (pixels+1)//2*4
        self.packed = self.pitch*3 + (pixels*4 if variance else 0)
        self.checks = (pixels+511)//512 if self.half and job.get("gpuCheck") else 0
        self.packed += 4*self.checks
        self.size = int(np.prod(shape)) * 4
        if self.half:
            self.size += self.packed - pixels*16
        triple = borrow and job["workers"] == 2 and "--exr-pipeline" in job["command"]
        self.slots = 3 if triple else 2 if borrow else 1
        if borrow and (not self.checks or shape[0]!=1 or variance or job["workers"]!=self.slots-1):
            raise ValueError("Shared EXR views require one checked color plane and one spare mapping slot")
        self.borrow = borrow
        self.count = job["frames"]
        self.start = job["start"]
        self.index = 0
        self.command = [*job["command"], "--exr-triple" if triple else "--exr-pair"] if borrow else job["command"]

    def __enter__(self):
        # The renderer normalizes option values to lowercase.
        name = "shaderlab_" + uuid.uuid4().hex
        self.shared = mmap.mmap(-1, self.size*self.slots, tagname=name)
        self.started = time.perf_counter()
        try:
            self.child = subprocess.Popen([*self.command, "--exr-stream=" + name],
                                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
        except BaseException:
            self.shared.close()
            raise
        return self

    def read(self):
        if not self.sync:
            return self._receive()
        if not self.pending:
            # Copy at most one batch privately. Hold its last ACK until
            # every EXR in this batch has been saved, including the tail.
            for _ in range(min(self.batch,self.count-self.index)):
                self.pending.append(self._receive())
        if not self.pending:
            raise RuntimeError("No synchronous frames left")
        return self.pending.popleft()

    def _receive(self):
        if self.sync and self.index:
            self.release()
        expected = struct.pack("<4I", self.index, self.start + self.index, self.size, self.count)
        packet = self.child.stdout.read(len(expected))
        if packet != expected or self.index >= self.count:
            raise RuntimeError(f"Missing or mismatched DX12 frame {self.start + self.index}. "
                               "Check .shaderlab_trace.txt and .shader_errors.txt.")
        # Guides and temporal history may retain views into previous planes.
        if self.half:
            _, h, w, _ = self.shape
            offset = self.size*(self.index % self.slots)
            if self.checks:
                passed = (np.frombuffer(self.shared, "<u4", self.checks,
                                        offset+self.packed-4*self.checks) == 0x48414c46).all()
                if not passed:
                    raise ValueError(f"Incomplete or overflowing HALF frame {self.start+self.index}. "
                                     "Retry without -ExrHalf.")
            color = np.frombuffer(self.shared, "<f2", count=3*self.pitch//2, offset=offset)
            if not self.borrow:
                color = color.copy()
            color = color.reshape(3,-1)[:, :h*w].reshape(3,h,w)
            marker = (np.frombuffer(self.shared, "<f4", h*w, 3*self.pitch).copy().reshape(h,w)
                      if self.variance else None)
            if self.borrow:
                planes = (color, None, None)
            else:
                aux = np.frombuffer(self.shared, "<f4", offset=self.packed).reshape(-1,h,w,4).copy()
                planes = (color, marker, [None, *aux])
        else:
            planes = np.frombuffer(self.shared, dtype="<f4").reshape(self.shape).copy()
        self.index += 1
        if not self.borrow and not self.sync:
            self.release()
        return planes

    def release(self):
        # ExrWriter joins the oldest future before submitting frame W.
        # Only then can the producer overwrite frame 0 with frame W+1.
        if self.index < self.slots:
            return
        if (self.sync or self.index < self.count) and self.child.stdin.write(b"A") != 1:
            raise BrokenPipeError("Failed to acknowledge DX12 frame")

    def finish(self):
        if self.pending:
            raise RuntimeError("Unconsumed synchronous batch")
        if self.sync and self.index == self.count:
            self.release()
        if self.index != self.count or self.child.wait() != 0:
            raise RuntimeError("Incomplete DX12 sequence")
        return (time.perf_counter() - self.started) * 1000

    def __exit__(self, *_):
        if self.child.poll() is None:
            self.child.kill()
        self.child.wait()
        self.child.stdout.close()
        self.child.stdin.close()
        if self.borrow:
            # On encoder failure the traceback may retain a NumPy view.
            # Let the final view release its mapping, preserving the exception.
            self.shared = None
        else:
            self.shared.close()


class ExrWriter:
    def __init__(self, workers):
        self.limit = workers
        self.pool = ThreadPoolExecutor(max_workers=workers)
        self.pending = deque()

    def submit(self, write, path, image, *, owned=False):
        if len(self.pending) >= self.limit:
            self.pending.popleft().result()
        # Snapshot mutable history and detach slices from large frame allocations.
        self.pending.append(self.pool.submit(write, path, image if owned else image.copy(order="C")))

    def finish(self):
        while self.pending:
            self.pending.popleft().result()

    def close(self):
        self.pool.shutdown(wait=True, cancel_futures=True)
