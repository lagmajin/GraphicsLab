"""Stateful cross-shore ShaderLab MPM transects. SI inputs, bed offsets in m."""
import struct
import numpy as np
from bake import pipelines, NODES
from scenes import defaults

X = np.linspace(-16., 16., 9)
Y = (np.arange(240)-120)*.05


class Transects:
    def __init__(self):
        lane, z, y = np.indices((9, 4, 464)).reshape(3, -1)
        self.lane = lane
        p = np.zeros((len(y), 12), '<f4')
        p[:, 0] = 4.25+.5*y
        p[:, 1] = 12*lane+3.25+.5*z
        p[:, 8] = p[:, 11] = 1
        self.device, self.buffers, self.stages = pipelines(
            dict(defaults('dry'), radius=0.), len(p), True)
        q = self.device.queue
        q.write_buffer(self.buffers[0], 0, p)
        q.write_buffer(self.buffers[3], 0, struct.pack('<I', len(p)))
        self.initial = self.profile(p[:, 0])

    def profile(self, position):
        # Linear mass splat followed by a conservative smoothing stencil.
        i = position.astype(int)
        index = self.lane*240+i
        f = position-i
        a = np.bincount(index, 1-f, 2160)+np.bincount(index+1, f, 2160)
        a = a.reshape(9, 240)*(.05/4)
        for _ in range(8):
            edge = .25*np.diff(a, axis=1)
            a[:, :-1] += edge
            a[:, 1:] -= edge
        return a

    def step(self, depth, speed):
        forcing = np.array([depth, speed], '<f4')
        if forcing.shape != (2, 9, 240) or not np.isfinite(forcing).all() or np.any(depth < 0):
            raise ValueError('expected finite 9x240 depth and speed fields')
        q = self.device.queue
        q.write_buffer(self.buffers[4], 0, forcing)
        cmd = self.device.create_command_encoder()
        for _ in range(8):
            cmd.clear_buffer(self.buffers[1])
            step = cmd.begin_compute_pass()
            for i, (pipe, group) in enumerate(self.stages):
                step.set_pipeline(pipe)
                step.set_bind_group(0, group)
                step.dispatch_workgroups(((NODES if i == 1 else len(self.lane))+63)//64)
            step.end()
        q.submit([cmd.finish()])
        state = np.frombuffer(q.read_buffer(self.buffers[0]), '<f4').reshape(-1, 12)
        if not np.isfinite(state).all() or np.any(state[:, 1]//12 != self.lane):
            raise ArithmeticError('invalid transect')
        return self.profile(state[:, 0])-self.initial
