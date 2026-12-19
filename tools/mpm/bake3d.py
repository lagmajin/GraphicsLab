"""GPU high-resolution 3D snow MLS-MPM bake and browser viewer."""
import argparse
import base64
import gzip
import json
import math
import struct
from pathlib import Path
import time
from itertools import product

import numpy as np
import wgpu

from scenes import ROOT, SNOW_MATERIALS, clip_name
from surface import extract as extract_surface, spray_points

N = 20 * 32 * 20 * 8
GX, GY, GZ = 96, 80, 96
NODES = GX * GY * GZ
SUBSTEPS = 8
DT_FRAME = 1 / 60

# Snow camera lock-style presets: floor friction, mu0, lambda0, compression,
# tension from the 2D snow lab, scaled for unit density and a 32-cell block.
PRESETS = {
    'powder': dict(floor=.65, mu=1.0, lam=2.0, compression=.060, tension=.020, hardening=6.0),
    'packed': dict(floor=.85, mu=1.5, lam=3.0, compression=.045, tension=.015, hardening=8.0),
    'wet': dict(floor=.85, mu=1.25, lam=2.5, compression=.050, tension=.015, hardening=5.0),
}

# collapse: the block starts on the floor. sphere: the block drops onto a
# static sphere (center x, y, z, radius in cells) that rests on the floor.
# rolling: the sphere moves along x by move * sin(omega * t) and rolls
# without slip, with period in frames (1 frame = 1.0 of shader time).
SCENES = {
    'collapse': dict(block_y=3, obstacle=None, move=0.0, period=0.0),
    'sphere': dict(block_y=30, obstacle=(48.0, 9.0, 48.0, 9.0), move=0.0, period=0.0),
    'rolling': dict(block_y=30, obstacle=(48.0, 9.0, 48.0, 9.0), move=6.0, period=280.0),
}


def scene_motion(scene):
    """Return (move amplitude, angular frequency) of the obstacle."""
    spec = SCENES[scene]
    omega = 2*math.pi/spec['period'] if spec['period'] else 0.0
    return spec['move'], omega


def initial_particles(scene='rolling'):
    """102,400 particles in a 20 x 32 x 20 cell block, 8 per cell."""
    i, j, k = np.meshgrid(np.arange(20), np.arange(32), np.arange(20), indexing='ij')
    base = np.column_stack((38 + i.ravel(), SCENES[scene]['block_y'] + j.ravel(),
                            38 + k.ravel())).astype(np.float64)
    sub = np.array(list(product((.25, .75), repeat=3)), dtype=np.float64)
    pos = (base[:, None, :] + sub[None, :, :]).reshape(-1, 3)
    pos += np.random.default_rng(731).uniform(-.10, .10, pos.shape)
    rec = np.zeros((len(pos), 32), np.float32)
    rec[:, 0:3] = pos
    rec[:, 3] = 1.0  # J_p
    F = np.array([[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]], np.float32)
    rec[:, 20:32] = F.ravel()
    return rec


def make_pipelines(device, params, scene='rolling'):
    module = device.create_shader_module(code=Path(__file__).with_name('snow3d.wgsl').read_text())
    obstacle = SCENES[scene]['obstacle'] or (0.0, 0.0, 0.0, 0.0)
    move, omega = scene_motion(scene)
    constants = dict(mu=params['mu'], **{'lambda': params['lam']},
                     compression=params['compression'], tension=params['tension'],
                     hardening=params['hardening'], gravity=.018, floor=params['floor'],
                     obs_x=obstacle[0], obs_y=obstacle[1], obs_z=obstacle[2], obs_r=obstacle[3],
                     obs_move=move, obs_omega=omega)
    pipe_specs = [('scatter', [0, 1, 3]), ('solve', [1, 2, 4]), ('gather', [0, 2, 3, 4])]
    return module, constants, pipe_specs


def simulate(preset='powder', frames=180, output_every=2, sample_step=3, verbose=True,
             extract_mesh=False, mesh_spacing=1.0, mesh_iso=4.0, scene='rolling',
             spray_limit=1600):
    params = PRESETS[preset]
    adapter = wgpu.gpu.request_adapter_sync()
    if adapter is None:
        raise RuntimeError('No GPU adapter available')
    if verbose:
        print(adapter.info, flush=True)
    device = adapter.request_device_sync()
    usage = wgpu.BufferUsage
    storage = usage.STORAGE | usage.COPY_DST | usage.COPY_SRC
    pbuf = device.create_buffer(size=N*128, usage=storage)
    gbuf = device.create_buffer(size=NODES*16, usage=storage)
    vbuf = device.create_buffer(size=NODES*16, usage=storage)
    cbuf = device.create_buffer(size=16, usage=usage.UNIFORM | usage.COPY_DST)
    tbuf = device.create_buffer(size=16, usage=usage.UNIFORM | usage.COPY_DST)
    buffers = [pbuf, gbuf, vbuf, cbuf, tbuf]
    q = device.queue
    init = initial_particles(scene)
    q.write_buffer(pbuf, 0, init)
    q.write_buffer(cbuf, 0, struct.pack('<I', N))
    module, constants, pipe_specs = make_pipelines(device, params, scene)
    stages = []
    for name, bindings in pipe_specs:
        keys = {'scatter': ('mu', 'lambda', 'compression', 'tension', 'hardening'),
                'solve': ('gravity', 'floor', 'obs_x', 'obs_y', 'obs_z', 'obs_r',
                          'obs_move', 'obs_omega'),
                'gather': ('obs_x', 'obs_y', 'obs_z', 'obs_r', 'obs_move', 'obs_omega')}[name]
        pipe = device.create_compute_pipeline(layout='auto', compute=dict(
            module=module, entry_point=name,
            constants={'cfg_'+k: constants[k] for k in keys}))
        group = device.create_bind_group(layout=pipe.get_bind_group_layout(0), entries=[
            dict(binding=i, resource=dict(buffer=buffers[i])) for i in bindings])
        stages.append((pipe, group))
    sample_idx = np.sort(np.random.default_rng(17).choice(N, N//sample_step, replace=False))
    history = [init[sample_idx, :3].copy()]
    times = [0.0]
    meshes = []
    sprays = []
    if extract_mesh:
        meshes.append(extract_surface(init[:, :3], spacing=mesh_spacing, iso=mesh_iso)[:3])
        sprays.append(np.zeros((0, 3), np.float32))
    t0 = time.time()
    for frame in range(1, frames + 1):
        # Submit per substep so the obstacle clock advances with each step.
        for s in range(SUBSTEPS):
            t = (frame - 1) + (s + 1) * (1/SUBSTEPS)
            q.write_buffer(tbuf, 0, struct.pack('<4f', t, 0.0, 0.0, 0.0))
            cmd = device.create_command_encoder()
            cmd.clear_buffer(gbuf)
            step = cmd.begin_compute_pass()
            for i, (pipe, group) in enumerate(stages):
                step.set_pipeline(pipe)
                step.set_bind_group(0, group)
                steps = NODES if i == 1 else N
                step.dispatch_workgroups((steps + 63) // 64)
            step.end()
            q.submit([cmd.finish()])
        if frame % output_every == 0:
            raw = q.read_buffer(pbuf, 0, N*128)
            state = np.frombuffer(raw, np.float32).reshape(N, 32)
            pos_full = state[:, :3]
            pos = pos_full[sample_idx].copy()
            if not np.isfinite(pos).all():
                raise ArithmeticError(f'Invalid particle at frame {frame}')
            history.append(pos)
            times.append(frame * DT_FRAME)
            if extract_mesh:
                verts, normals, tris, d = extract_surface(pos_full, spacing=mesh_spacing, iso=mesh_iso)
                meshes.append((verts, normals, tris))
                sprays.append(spray_points(pos_full, state[:, 4:7], d, (0, 0, 0), mesh_spacing,
                                           mesh_iso, limit=spray_limit, seed=frame))
            if verbose and (frame % (output_every*15) == 0 or frame == frames):
                mn, mx = history[-1].min(0), history[-1].max(0)
                print(f'frame {frame:3d}  {time.time()-t0:5.1f}s  '
                      f'min {mn.round(1)}  max {mx.round(1)}', flush=True)
    history = np.asarray(history, np.float32)
    times = np.asarray(times, np.float32)
    if extract_mesh:
        return history, times, params, meshes, sprays
    return history, times, params


def export(path, history, times, preset, params, meshes, sprays, scene):
    vcounts = [len(v) for v, n, t in meshes]
    tcounts = [len(t) for v, n, t in meshes]
    scounts = [len(s) for s in sprays]
    if max(vcounts) >= 65536:
        raise ValueError('mesh has too many vertices for uint16 indices')
    verts = np.concatenate([np.rint(v*256).astype('<u2') for v, n, t in meshes], axis=0)
    normals = np.concatenate([np.clip(np.rint(n*127), -127, 127).astype('i1')
                              for v, n, t in meshes], axis=0)
    indices = np.concatenate([t.astype('<u2') for v, n, t in meshes], axis=0)
    dust = np.concatenate([np.rint(s*256).astype('<u2') for s in sprays], axis=0)
    blob = gzip.compress(indices.tobytes() + verts.tobytes() + normals.tobytes() + dust.tobytes(),
                         compresslevel=9)
    obstacle = SCENES[scene]['obstacle']
    payload = dict(
        frames=len(meshes), fps=round(float(1/np.mean(np.diff(times))), 3),
        times=times.tolist(), material='snow', preset=preset, scene=scene,
        fullPoints=N, scale=256, vcounts=vcounts, tcounts=tcounts, scounts=scounts,
        obstacle=list(obstacle) if obstacle else None,
        motion=list(scene_motion(scene)),
        compression='mesh-gzip+base64', data=base64.b64encode(blob).decode(), params=params,
    )
    template = Path(__file__).with_name('snow3d.html').read_text(encoding='utf8')
    path.write_text(template.replace('__DATA__', json.dumps(payload, separators=(',', ':'))),
                    encoding='utf8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--preset', choices=tuple(PRESETS), default='powder')
    parser.add_argument('--scene', choices=tuple(SCENES), default='rolling')
    parser.add_argument('--frames', type=int, default=180)
    parser.add_argument('--output-every', type=int, default=2)
    parser.add_argument('--sample', type=int, default=3)
    parser.add_argument('--name', type=clip_name, default='snow3d')
    parser.add_argument('--no-html', action='store_true')
    args = parser.parse_args()
    history, times, params, meshes, sprays = simulate(
        args.preset, args.frames, args.output_every, args.sample, extract_mesh=True,
        scene=args.scene)
    base = ROOT/'build'/args.name
    base.parent.mkdir(exist_ok=True)
    raw = base.with_suffix('.npz')
    np.savez_compressed(raw, positions=history, times=times)
    if not args.no_html:
        export(base.with_suffix('.html'), history, times, args.preset, params, meshes, sprays,
               args.scene)
        print(base.with_suffix('.html'))
    print(f'{len(history)} frames, {history.shape[1]} sampled points, '
          f'{len(meshes[-1][0])} final vertices, {len(sprays[-1])} final dust points, {raw}')
