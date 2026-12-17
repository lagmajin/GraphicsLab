"""Bake ShaderLab Studio in grid units (one grid spacing = 1.25 display cells)."""
from pathlib import Path
import struct
import numpy as np
import wgpu

from scenes import SCENES, HEADER, options
NODES = 240 * 112
CAPACITY = 10000


def feed(frame, rng, scene):
    if scene == 'column':
        if frame:
            return np.empty((0,12), np.float32)
        # Four points per cell with slight jitter to break the lattice.
        y, x = np.mgrid[0:128, 0:64]
        p = np.zeros((x.size, 12), np.float32)
        p[:, 0] = 104.25 + 0.5*x.ravel()
        p[:, 1] = 3.25 + 0.5*y.ravel()
        p[:, :2] += rng.uniform(-0.06, 0.06, (x.size, 2))
        p[:, 8] = p[:, 11] = 1
        return p
    t = frame / 60
    def ease(start, duration):
        u = np.clip((t-start)/duration, 0, 1)
        return u*u*(3-2*u)
    x = -29 + 46*ease(1.05, 2.15) - 5*ease(4.15, 1.25)
    x += 2.3*np.sin(2.3*t) + 0.55*np.sin(6.7*t)
    if scene == 'dome':
        x = 7*np.sin(1.35*t) + 1.5*np.sin(3.8*t)
    # Meter individual points over the nozzle cross-section. A cumulative
    # count keeps total mass fixed without four-point bursts at one x.
    total = 8876 if scene == 'jets' else 8724
    batch = 2 if scene == 'jets' else 1
    n = batch * (((frame+1)*total)//(350*batch) - (frame*total)//(350*batch))
    p = np.zeros((n, 12), np.float32)
    # Jitter within a frame of emission, independent of the lateral strata.
    phase = (rng.permutation(n)+rng.random(n))/n - 0.5
    width = 4.35 + 0.48*np.sin(4.1*t) + 0.20*np.sin(11.3*t)
    if scene == 'jets':
        side = np.where(np.arange(n) % 2, 1., -1.)
        p[:, 0] = 120 + side*33 + rng.uniform(-2.7,2.7,n)
        p[:, 2] = -side*0.75
    else:
        strata = 2*(np.arange(n)+rng.random(n))/n-1
        p[:, 0] = 120 + x/1.25 + width*strata*(0.66 + 0.34*strata**2)/1.25
        # A few grains break away beyond the dense core. Stagger the
        # sides so silhouettes do not acquire paired, symmetric lobes.
        edge = 0 if frame%2 else n-1
        p[edge, 0] += np.sign(strata[edge])*rng.uniform(0.4, 2.2)
        # Edge grains are less confined. Balance their small outward
        # impulses so the source does not steer the whole stream sideways.
        spread = strata**7 * rng.uniform(0.015, 0.13, n)
        p[:, 2] = spread - spread.mean()
    jitter = rng.uniform([-0.055, -0.075], [0.055, 0.075], (n, 2))
    p[:, 3] = -0.8
    p[:, 2:4] += jitter - jitter.mean(axis=0)
    p[:, 0] += phase*p[:, 2]
    p[:, 1] = 90.2 + phase*p[:, 3]
    p[:, 8] = p[:, 11] = 1
    return p


def pipelines(settings, capacity=CAPACITY, coastal=False):
    adapter = wgpu.gpu.request_adapter_sync()
    print(adapter.info, flush=True)
    device = adapter.request_device_sync()
    usage = wgpu.BufferUsage
    storage = usage.STORAGE | usage.COPY_DST | usage.COPY_SRC
    buffers = [device.create_buffer(size=n, usage=storage) for n in
               (capacity*48, NODES*12, NODES*8)]
    buffers.append(device.create_buffer(size=16, usage=usage.UNIFORM | usage.COPY_DST))
    # WebGPU zero initializes both buffers for uncoupled runs.
    buffers.extend(device.create_buffer(size=n*4, usage=storage) for n in (4320 if coastal else 240, capacity))
    module = device.create_shader_module(code=Path(__file__).with_name('sand.wgsl').read_text())
    stages = []
    for name, bindings in [('scatter', [0,1,3,4,5]), ('solve', [1,2]), ('gather', [0,1,2,3])]:
        keys = {'scatter': ('friction','cohesion'), 'solve': ('gravity','floor','radius'),
                'gather': ('radius','gravity')}[name]
        pipe = device.create_compute_pipeline(layout='auto', compute=dict(
            module=module, entry_point=name, constants={'cfg_coast': coastal, **{'cfg_'+k: settings[k] for k in keys}}))
        group = device.create_bind_group(layout=pipe.get_bind_group_layout(0), entries=[
            dict(binding=i, resource=dict(buffer=buffers[i])) for i in bindings])
        stages.append((pipe, group))
    return device, buffers, stages


def simulate(scene, settings, *, shore=None):
    device, buffers, stages = pipelines(settings)
    rng = np.random.default_rng(731)
    count = 0
    q = device.queue
    for frame in range(720):
        if frame < 350:
            p = feed(frame, rng, scene)
            if len(p):
                q.write_buffer(buffers[0], count*48, p)
                count += len(p)
                q.write_buffer(buffers[3], 0, struct.pack('<I', count))
        if shore is not None:
            q.write_buffer(buffers[4], 0, shore[frame])
        cmd = device.create_command_encoder()
        for _ in range(8):
            cmd.clear_buffer(buffers[1])
            step = cmd.begin_compute_pass()
            for i, (pipe, group) in enumerate(stages):
                step.set_pipeline(pipe)
                step.set_bind_group(0, group)
                step.dispatch_workgroups(((NODES if i == 1 else count)+63)//64)
            step.end()
        q.submit([cmd.finish()])
        state = np.frombuffer(q.read_buffer(buffers[0], 0, count*48), np.float32).reshape(count, 12)
        if not np.isfinite(state).all():
            raise ArithmeticError(f'Invalid particle at frame {frame+1}')
        if shore is None:
            yield state
        else:
            wet = np.frombuffer(q.read_buffer(buffers[5], 0, count*4), np.float32)
            yield state, wet


if __name__ == '__main__':
    scene, settings, path = options()
    print(path, scene, settings, flush=True)
    path.parent.mkdir(exist_ok=True)
    tmp = path.with_suffix('.tmp')
    with tmp.open('wb') as out:
        out.write(b'MPM2' + HEADER.pack(SCENES.index(scene), *settings.values()))
        for frame, state in enumerate(simulate(scene, settings), 1):
            out.write(struct.pack('<I', len(state)))
            out.write(state[:, :4].astype('<f4').tobytes())
            if frame % 60 == 0:
                print(frame, len(state), state[:, :2].min(0), state[:, :2].max(0),
                      np.linalg.norm(state[:, 2:4], axis=1).mean(), flush=True)
    tmp.replace(path)
