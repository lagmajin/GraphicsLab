"""Convert the renderer's float4 readback to linear RGB EXRs and filter in linear light."""
import argparse
from contextlib import ExitStack
import ctypes as ct
import json
import os
from pathlib import Path

os.environ["OPENCV_IO_ENABLE_OPENEXR"] = "1"
import cv2 as cv
import numpy as np


def compression_code(name):
    return getattr(cv, "IMWRITE_EXR_COMPRESSION_" + ("NO" if name == "none" else name.upper()))


def load_exr_runtime():
    import sys
    runtime = str(Path(__file__).resolve().parent / "exr_runtime")
    sys.path.insert(0, runtime)
    try:
        import OpenEXR as exr
    except ImportError:
        exr = None
    finally:
        sys.path.remove(runtime)
    if exr and not hasattr(exr, "set_global_thread_count"):
        exr = None
    return exr


def sync_float_encoder(compression, thread_limit, timings=None):
    import io
    import time
    exr = load_exr_runtime()
    if not exr:
        return lambda path, rgb: save_exr(path, rgb, compression), "OpenCV"
    threads = min(os.cpu_count() or 1, thread_limit)
    exr.set_global_thread_count(threads)
    codec = getattr(exr, ("NO" if compression == "none" else compression.upper()) + "_COMPRESSION")

    def encode(path, rgb):
        if rgb.ndim != 3 or rgb.shape[2] != 3:
            return save_exr(path, rgb, compression)
        if not np.isfinite(rgb).all():
            raise ValueError(f"Non-finite radiance in {path}")
        # Block until all chunks of this frame have been written.
        planar = np.ascontiguousarray(rgb.transpose(2,0,1), dtype=np.float32)
        image = exr.File({"compression": codec}, dict(zip("RGB", planar)), num_threads=threads)
        start = time.perf_counter()
        # Finish the chunk table in memory, then issue one sequential write.
        # Older OpenEXR bindings only accept filename arguments.
        with io.BytesIO() as encoded:
            try:
                image.write(encoded)
            except TypeError:
                image.write(str(path))
                return
            compressed = time.perf_counter()
            with encoded.getbuffer() as data:
                n = len(data)
                if path.write_bytes(data) != n:
                    raise OSError(f"Short EXR write: {path}")
            if timings is not None:
                timings.append((path.name, (compressed-start)*1000,
                                (time.perf_counter()-compressed)*1000, n))
    return encode, "OpenEXR"


def half_encoder(compression, workers, thread_limit=8):
    exr = load_exr_runtime()
    if exr:
        threads = min(os.cpu_count() or 1, thread_limit)
        exr.set_global_thread_count(threads)
        codec = getattr(exr, ("NO" if compression == "none" else compression.upper()) + "_COMPRESSION")

    def encode(path, planar, *, gpu_checked=False):
        if planar.dtype != np.float16 or planar.shape[0] != 3 or (not gpu_checked and not np.isfinite(planar).all()):
            raise ValueError(f"Invalid HALF image or HDR overflow in {path}. Retry without -ExrHalf.")
        if exr:
            channels = dict(zip("RGB", planar))
            exr.File({"compression": codec}, channels, num_threads=max(1, threads//workers)).write(str(path))
        else:
            pixels = np.ascontiguousarray(planar[::-1].transpose(1,2,0), dtype=np.float32)
            if not cv.imwrite(str(path), pixels, [cv.IMWRITE_EXR_TYPE, cv.IMWRITE_EXR_TYPE_HALF,
                                                   cv.IMWRITE_EXR_COMPRESSION, compression_code(compression)]):
                raise OSError(path)
    return encode, "OpenEXR" if exr else "OpenCV"


def verify_half_output(encode, path, planar):
    # Diagnostic path only. Compare the decoded file with a private snapshot
    # acquired before the worker could be delayed by compression or I/O.
    shared, expected = planar
    encode(path, shared)
    decoded = cv.imread(str(path), cv.IMREAD_UNCHANGED)
    if decoded is None or decoded.shape != (*expected.shape[1:], 3) or not all(
            np.array_equal(decoded[..., 2-i], expected[i]) for i in range(3)):
        raise ValueError(f"EXR pixels differ from the checked GPU readback in {path}")


def save_exr(path, rgb, compression="zip"):
    if not np.isfinite(rgb).all():
        raise ValueError(f"Non-finite radiance in {path}")
    pixels = rgb if rgb.ndim == 2 else rgb[:, :, ::-1]
    if not cv.imwrite(str(path), pixels, [cv.IMWRITE_EXR_TYPE, cv.IMWRITE_EXR_TYPE_FLOAT,
                                          cv.IMWRITE_EXR_COMPRESSION, compression_code(compression)]):
        raise OSError(path)


def decode_surface_guides(planes):
    if planes.ndim != 4 or planes.shape[0] != 2 or planes.shape[-1] != 4:
        raise ValueError("Expected albedo and world normal float4 planes")
    albedo, normal = planes
    if not (np.isfinite(planes).all() and (albedo[..., 3] == -2).all()
            and (normal[..., 3] == -3).all() and (albedo[..., :3] >= 0).all()
            and (albedo[..., :3] <= 1.00001).all() and (np.abs(normal[..., :3]) <= 1.00001).all()):
        raise ValueError("Invalid or incomplete surface guides")
    return tuple(np.ascontiguousarray(x[..., :3], dtype=np.float32) for x in planes)


class SpatialFilter:
    """One CPU or CUDA device and fixed-size OIDN bindings for an offline sequence."""

    def __init__(self, backend="cpu"):
        self.active = "none"
        self.backend = backend
        self.gpu = {}
        self.compact = False
        self.uploaded = self.downloaded = 0
        self.history_key = self.kernel = None
        self.api = self.device = self.search_path = None
        self.filters = {}
        self.shape = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        for filt, _ in self.filters.values():
            self.api.oidnReleaseFilter(filt)
        self.filters.clear()
        for buf in self.gpu.values():
            self.api.oidnReleaseBuffer(buf)
        self.gpu.clear()
        if self.device:
            self.api.oidnReleaseDevice(self.device)
            self.device = None
        if self.search_path:
            self.search_path.close()
            self.search_path = None

    def _check(self):
        message = ct.c_char_p()
        if self.api.oidnGetDeviceError(self.device, ct.byref(message)):
            raise RuntimeError(message.value)

    def _buffer(self, name, bytes_per_pixel=12):
        if name not in self.gpu:
            count = self.shape[0]*self.shape[1]*bytes_per_pixel
            buf = ct.c_void_p(self.api.oidnNewBuffer(self.device, ct.c_size_t(count)))
            if not buf:
                self._check()
                raise RuntimeError("OIDN allocation failed")
            self.gpu[name] = buf
        return self.gpu[name]

    def _upload(self, name, image):
        array = np.ascontiguousarray(image)
        self.api.oidnWriteBuffer(self.gpu[name], ct.c_size_t(0), ct.c_size_t(array.nbytes),
                                 ct.c_void_p(array.ctypes.data))
        self._check()
        self.uploaded += array.nbytes

    def _download(self, name):
        result = np.empty(self.shape, np.float32)
        self.api.oidnReadBuffer(self.gpu[name], ct.c_size_t(0), ct.c_size_t(result.nbytes),
                                ct.c_void_p(result.ctypes.data))
        self._check()
        self.downloaded += result.nbytes
        return result

    def resolve_primary(self, rgb, surface, motion):
        """Execute both OIDN passes and the primary history kernel on one device."""
        self._execute(rgb, None, False, resident=True)
        if surface is not None:
            self._execute(rgb, surface, True, resident=True)
        return self.finish_primary(motion, surface is not None)

    def finish_primary(self, motion, guided):
        """Resolve the current OIDN buffers, including when replay exports both passes."""
        if motion.shape != self.shape or motion.dtype != np.float32:
            raise ValueError("Expected matching float32 primary motion")
        if not np.isfinite(motion).all() or motion[..., 2].min() < 0 or motion[..., 2].max() > 1:
            raise ValueError("Invalid primary motion")
        self._buffer("motion")
        if self.history_key:
            self._upload("motion", motion)
        dst = "history1" if self.history_key == "history0" else "history0"
        self._buffer(dst)
        self.api.oidnSyncDevice(self.device)
        self._check()

        def address(name):
            if name is None:
                return None
            data = self.api.oidnGetBufferData(self.gpu[name])
            if not data:
                raise RuntimeError("OIDN CUDA buffer unavailable")
            return data

        status = self.kernel.temporalResolve(
            address("output"), address("guided_output" if guided else None),
            address("motion"), address(self.history_key), address(dst), self.shape[1], self.shape[0])
        if status:
            raise RuntimeError(f"CUDA temporal resolve failed with error {status}")
        self.history_key = dst
        return self._download(dst)

    def start_primary(self, compact=True):
        dll = Path(__file__).resolve().parents[1]/"build/temporal/temporal_cuda.dll"
        if self.filters:
            raise RuntimeError("Select temporal mode before binding OIDN filters")
        self.kernel = ct.CDLL(str(dll))
        self.kernel.temporalResolve.argtypes = [ct.c_void_p]*5 + [ct.c_int]*2
        self.compact = compact
        self.history_key = None

    def _bind(self, guided):
        api, ptr, size = self.api, ct.c_void_p, ct.c_size_t
        filt = ptr(api.oidnNewFilter(self.device, b"RT"))
        if not filt:
            raise RuntimeError("Cannot create OIDN RT filter")
        buffers = {}
        self.filters[guided] = (filt, buffers)
        names = ["color", "output"] + (["albedo", "normal"] if guided else [])
        for name in names:
            dims = (3, size(self.shape[1]), size(self.shape[0]), size(0), size(0), size(0))
            if self.active == "cuda":
                key = "guided_output" if self.kernel and guided and name == "output" else name
                half = self.compact and name in ("albedo", "normal")
                if half:
                    dims = (259, *dims[1:])  # OIDN_FORMAT_HALF3
                api.oidnSetFilterImage(filt, name.encode(), self._buffer(key, 6 if half else 12), *dims)
            else:
                arr = buffers[name] = np.empty(self.shape, dtype=np.float32)
                api.oidnSetSharedFilterImage(filt, name.encode(), ptr(arr.ctypes.data), *dims)
        api.oidnSetFilterBool(filt, b"hdr", ct.c_bool(True))
        if guided:
            # Direct first-hit attributes have no indirect radiance noise.
            # Coverage at silhouettes is still sampled, so blend with color-only.
            api.oidnSetFilterBool(filt, b"cleanAux", ct.c_bool(True))
        api.oidnCommitFilter(filt)
        self._check()

    def apply(self, rgb, surface=None):
        return self._execute(rgb, surface, False)

    def _execute(self, rgb, surface, reuse_color, resident=False):
        if rgb.ndim != 3 or rgb.shape[-1] != 3 or rgb.dtype != np.float32:
            raise ValueError("Expected float32 RGB")
        if surface is not None and (len(surface) != 2 or any(
                a.shape != rgb.shape or a.dtype != np.float32 for a in surface)):
            raise ValueError("Invalid surface guide dimensions or format")
        if not self.device:
            folder = Path(__file__).resolve().parent / "oidn" / "bin"
            dll = folder / "OpenImageDenoise.dll"
            if not dll.exists():
                if resident or surface is not None or self.backend == "cuda":
                    raise RuntimeError("Guided filtering requires OIDN. Use -NoDenoise for guide export only.")
                return rgb
            self.search_path = os.add_dll_directory(str(folder))
            self.api = ct.CDLL(str(dll))
            self.api.oidnNewDevice.restype = ct.c_void_p
            self.api.oidnNewFilter.restype = ct.c_void_p
            self.api.oidnGetBufferData.restype = ct.c_void_p
            self.api.oidnNewBuffer.restype = ct.c_void_p
            self.active = self.backend
            if self.backend == "auto":
                self.active = "cuda" if any(
                    self.api.oidnGetPhysicalDeviceInt(i, b"type") == 3
                    for i in range(self.api.oidnGetNumPhysicalDevices())) else "cpu"
            self.device = ct.c_void_p(self.api.oidnNewDevice({"cpu": 1, "cuda": 3}[self.active]))
            if not self.device:
                raise RuntimeError(f"Cannot initialize OIDN {self.active}")
            self.api.oidnCommitDevice(self.device)
            self._check()
            self.shape = rgb.shape
        if resident and self.active != "cuda":
            raise RuntimeError("CUDA device required")
        if rgb.shape != self.shape:
            raise ValueError("OIDN sequence resolution changed")
        guided = surface is not None
        if guided not in self.filters:
            self._bind(guided)
        filt, buffers = self.filters[guided]
        if self.active == "cuda":
            inputs = [] if reuse_color else [("color", rgb)]
            if guided:
                inputs.extend(zip(("albedo", "normal"), surface))
            for name, image in inputs:
                self._upload(name, cv.convertFp16(image) if self.compact and name != "color" else image)
            self.api.oidnExecuteFilter(filt)
            self._check()
            if resident:
                return None
            return self._download("guided_output" if self.kernel and guided else "output")
        np.copyto(buffers["color"], rgb)
        if guided:
            np.copyto(buffers["albedo"], surface[0])
            np.copyto(buffers["normal"], surface[1])
        self.api.oidnExecuteFilter(filt)
        self._check()
        # Temporal history must not alias the next frame's output buffer.
        return buffers["output"].copy()

    def filter_frame(self, rgb, surface=None):
        try:
            color = self.apply(rgb)
            if surface is None:
                return color
            # Both filters share the CUDA color buffer. Only upload RGB once.
            guided = self._execute(rgb, surface, True) if self.gpu else self.apply(rgb, surface)
            return 0.5 * color + 0.5 * guided
        except RuntimeError as exc:
            if self.backend != "auto" or self.active != "cuda":
                raise
            import warnings
            warnings.warn(f"OIDN CUDA failed ({exc}), retrying on CPU", RuntimeWarning)
            self.__exit__(None, None, None)
            self.backend = "cpu"
            return self.filter_frame(rgb, surface)


def suppress_fireflies(rgb, surface, sigma):
    """Soft-limit isolated HDR peaks before OIDN. Preserve hue and raw input."""
    if sigma == 0:
        return rgb
    if not 0 < sigma <= 100 or surface is None:
        raise ValueError("Firefly filtering needs positive sigma and surface guides")
    albedo, normal = surface
    peak = np.max(rgb, axis=2)
    median = cv.medianBlur(peak, 5)
    # Robust local scale estimate. A floor proportional to the local level
    # prevents tiny deviations on nearly constant patches from being clipped.
    deviation = cv.medianBlur(np.abs(peak - median), 5)
    threshold = median + sigma * np.maximum(1.4826 * deviation, .15 * median)
    ring = np.ones((3, 3), np.uint8)
    ring[1, 1] = 0
    neighbor = cv.dilate(peak, ring)
    threshold = np.maximum(threshold, 1.4 * neighbor)
    # Keep silhouettes, material boundaries and missing guides untouched.
    flat = np.sum(normal * normal, axis=2) > .95
    for guide, tolerance in ((normal, .2), (albedo, .1)):
        spread = cv.dilate(guide, ring) - cv.erode(guide, ring)
        flat &= np.max(spread, axis=2) < tolerance
        flat &= np.max(np.abs(guide - cv.blur(guide, (3, 3))), axis=2) < tolerance
    excess = np.maximum(0, peak - threshold)
    knee = np.maximum(.25 * threshold, 1e-6)
    limited = threshold + knee * excess / (knee + excess)
    scale = np.where(flat & (excess > 0), limited / np.maximum(peak, 1e-12), 1)
    return rgb * scale[..., None]


def spatial(rgb):
    with SpatialFilter() as engine:
        return engine.apply(rgb)


def guide(rgb):
    y = rgb @ np.array([0.2126, 0.7152, 0.0722], np.float32)
    return np.clip(255 * np.log1p(np.maximum(y, 0)) / np.log(17), 0, 255).astype(np.uint8)


def flow(a, b):
    return cv.calcOpticalFlowFarneback(a, b, None, 0.5, 4, 15, 3, 5, 1.2, 0)


def decode_variance(marker):
    if not ((marker >= -1.5) & (marker <= -1)).all():
        raise ValueError("Invalid variance guide or incomplete GPU output")
    return np.square(marker + 1)


def check_variance(v, shape):
    if v is None or v.shape != shape or v.dtype != np.float32 or not ((v >= 0) & (v <= .25)).all():
        raise ValueError("Expected matching float32 primary variance in [0, 0.25]")


def temporal(current, previous, history, variance=None, previous_variance=None,
             path=None, previous_path=None, reflection_only=False,
             glass=None, previous_glass=None, primary=False):
    """Reproject color and optional primary normal variance with the same flow."""
    # A fully specified geometric field needs neither direction of optical flow.
    geometric = (path is not None and path.shape == current.shape and glass is None
                 and np.all(path[..., 2] >= 0))
    if reflection_only or geometric:
        if path is None:
            raise ValueError("Reflection history requires traced motion")
        back = path[..., :2]
        now = current[..., 0]
    else:
        now, last = guide(current), guide(previous)
        back = flow(now, last)
    if glass is not None or previous_glass is not None:
        if reflection_only or path is None or glass is None or previous_glass is None:
            raise ValueError("Surface fallback requires a pair of transmission guides")
        if glass.shape != now.shape or previous_glass.shape != now.shape:
            raise ValueError("Surface guide dimension mismatch")
    if path is not None or previous_path is not None:
        for field in (path, previous_path):
            if (field is None or field.shape != current.shape or field.dtype != np.float32 or
                    not np.isfinite(field).all() or not (np.abs(field[..., 2]) <= 1).all()):
                raise ValueError("Invalid specular motion field")
        tracked = path[..., 2] >= 0
        if glass is not None:
            fallback = (path[..., 2] == 0) & (glass > 0)
            tracked &= ~fallback
        back = np.where(tracked[..., None], path[..., :2], back)
    height, width = now.shape
    y, x = np.indices(now.shape, dtype=np.float32)
    x += back[..., 0]
    y += back[..., 1]
    valid = (x >= 0) & (x <= width-1) & (y >= 0) & (y <= height-1)

    def warp(a):
        return cv.remap(a, x, y, cv.INTER_LINEAR, borderMode=cv.BORDER_REPLICATE)

    error = 0 if reflection_only or geometric else np.sum((back + warp(flow(last, now))) ** 2, axis=2)
    if geometric:
        valid &= path[..., 2] > 0
        error = -np.log(np.maximum(path[..., 2], 1e-8))
    elif path is not None:
        # A matching pair of traced paths supersedes the optical round trip.
        # Do not drag a departing specular object onto the ordinary background.
        visible = warp((previous_path[..., 2] < 0).astype(np.float32)) == 1
        if glass is not None:
            # Require the entire optical bilinear footprint to remain on the
            # same side of the same primary dielectric. Never interpolate IDs.
            same = fallback & (error < .25)
            for u in (np.floor(x), np.ceil(x)):
                for v in (np.floor(y), np.ceil(y)):
                    same &= previous_glass[v.clip(0, height-1).astype(int),
                                           u.clip(0, width-1).astype(int)] == glass
            visible = np.where(fallback, same, visible)
        valid &= np.where(tracked, path[..., 2] > 0, visible)
        error = np.where(tracked, -np.log(np.maximum(path[..., 2], 1e-8)), error)
    if reflection_only:
        valid &= tracked
    old = warp(history)
    current_log = np.log1p(np.maximum(current, 0))
    delta = np.mean(np.abs(current_log -
                           np.log1p(np.maximum(old, 0))), axis=2)
    weight, tolerance = 0.72, 0.18
    if variance is not None or previous_variance is not None:
        check_variance(variance, now.shape)
        check_variance(previous_variance, now.shape)
        # Normalize after reprojection. Compare in RMS units, with a soft
        # floor for tiny moment changes caused by sampling and quantization.
        a, b = np.sqrt(variance), np.sqrt(warp(previous_variance))
        shared = np.minimum(a, b)
        stable = shared / (shared + 0.025)
        change = (a - b) / (0.02 + 0.5 * shared)
        error += np.minimum(change * change, 16)
        # Subpixel glints with inconsistent signs are often noise. Moving
        # reflections or coherent brightness changes must follow this frame.
        residual = np.mean(current_log -
                           np.log1p(np.maximum(warp(previous), 0)), axis=2)
        drift = np.abs(cv.blur(residual, (5, 5)))
        magnitude = cv.blur(np.abs(residual), (5, 5))
        coherence = drift / (magnitude + 0.001)
        speed2 = np.sum(back * back, axis=2)
        motion = np.maximum(speed2 / (speed2 + 0.16), coherence ** 2)
        # Opposite signs cancel in drift, leaving a proxy for flicker.
        # Keep the independent flow round-trip and variance rejection intact.
        motion /= 1 + ((magnitude - drift) / 0.04) ** 2
        weight = weight + stable * (0.19 - 0.76 * motion)
        tolerance = tolerance + 0.12 * stable * (1 - motion)
    if path is not None and not primary:
        # Increase reuse only after the geometric round trip. Preserve color
        # rejection and the spatial clamp for secondary light changes.
        weight = np.where(tracked, np.maximum(weight, .85), weight).astype(np.float32)
        tolerance = np.where(tracked, np.maximum(tolerance, .24), tolerance).astype(np.float32)
    if glass is not None:
        weight = np.where(fallback, .6, weight).astype(np.float32)
    confidence = valid * np.exp(-error - (delta / tolerance) ** 2)
    mean = cv.blur(current, (3, 3))
    sigma = np.sqrt(np.maximum(cv.blur(current * current, (3, 3)) - mean * mean, 0))
    limit = 1.5 * sigma + 0.01
    clipped = np.clip(old, mean - limit, mean + limit)
    return current + (weight * confidence)[..., None] * (clipped - current)


def split_spatial(rgb, reflected, current, reflection_path):
    """Partition the spatial estimate using local Monte Carlo energy ratios."""
    active = (reflection_path[..., 2:3] >= 0)
    # A single near-normal dielectric sample rarely reflects. Estimate its
    # share from nearby glass hits, excluding the background and HDR outliers.
    scale = active / (1 + np.maximum(rgb.mean(axis=2, keepdims=True), 0))
    def smooth(x):
        return cv.GaussianBlur(x * scale, (7, 7), 1.5)
    ratio = np.clip(smooth(reflected) / np.maximum(smooth(rgb), 1e-8), 0, 1)
    reflection = current * ratio * active
    return current - reflection, reflection


class FieldArgs(ct.Structure):
    _fields_ = [(key, ct.c_void_p) for key in
                "image path flow glass var old prior oldPath oldGlass oldVar out residual coords".split()]
    _fields_ += [(key, ct.c_int) for key in ("w", "h", "mode")]


class FieldHistory:
    """Independent device-side ping-pong banks. Commit only after both layers succeed."""
    def __init__(self, engine, required=False):
        self.engine = engine
        self.required = required
        self.frame = 0
        self.enabled = True
        engine.kernel.temporalField.argtypes = [ct.POINTER(FieldArgs)]

    def update(self, layers, previous, paths, variance, glass=None, primary=False):
        e = self.engine
        if not self.enabled:
            return None
        if e.active != "cuda" or e.kernel is None:
            if self.required:
                raise RuntimeError("CUDA temporal filtering requires a CUDA device")
            self.enabled = False
            return None
        h, w, _ = e.shape
        if variance is not None:
            check_variance(variance, (h,w))
        if glass is not None and (glass.shape != (h,w) or glass.dtype != np.float32):
            raise ValueError("Expected float32 glass IDs")
        for layer, path in zip(layers, paths):
            if layer.shape != e.shape or layer.dtype != np.float32:
                raise ValueError("Invalid CUDA layer")
            if path is not None and (path.shape != e.shape or path.dtype != np.float32
                    or not np.isfinite(path).all() or np.abs(path[...,2]).max() > 1):
                raise ValueError("Invalid CUDA motion")
        if len(layers) != len(paths) or len(layers) not in (1,2) or (
                len(layers)==2 and (glass is None or any(p is None for p in paths))) or (
                primary and (paths[0] is None or np.any(paths[0][...,2] < 0))):
            raise ValueError("Incomplete CUDA history inputs")
        schema = (len(layers), tuple(p is not None for p in paths), variance is not None,
                  glass is not None, primary)
        if self.frame and self.schema != schema:
            raise ValueError("CUDA history layout changed")
        self.schema = schema
        try:
            return self._run(layers, previous, paths, variance, glass, primary)
        except RuntimeError as exc:
            if self.required:
                raise
            import warnings
            warnings.warn(f"Falling back to CPU history: {exc}", RuntimeWarning)
            self.enabled = False
            return None

    def glass_frame(self, rgb, reflected, surface, paths, variance, glass, export=True):
        e = self.engine
        for img in (reflected, *paths):
            if img.shape != rgb.shape or img.dtype != np.float32 or not np.isfinite(img).all():
                raise ValueError("Invalid glass layer")
        if len(paths) != 2 or any(np.abs(p[...,2]).max() > 1 for p in paths):
            raise ValueError("Invalid glass motion")
        if variance is not None:
            check_variance(variance, rgb.shape[:2])
        if glass.shape != rgb.shape[:2] or glass.dtype != np.float32:
            raise ValueError("Invalid glass IDs")
        e._execute(rgb, None, False, resident=True)
        if surface is not None:
            e._execute(rgb, surface, True, resident=True)
        return self._run((None, None), None, paths, variance, glass, False,
                         (reflected, surface is not None, export))

    def _run(self, layers, previous, paths, variance, glass, primary, fused=None):
        e = self.engine
        h, w, _ = e.shape
        bank = str(self.frame % 2)
        last = str(1-self.frame % 2)
        def ptr(key, channels=3, image=None):
            buf = e._buffer(key, 4*channels)
            if image is not None:
                if image.nbytes != h*w*channels*4:
                    raise ValueError("CUDA buffer size mismatch")
                e._upload(key, image)
            address = e.api.oidnGetBufferData(buf)
            if not address:
                raise RuntimeError("CUDA field buffer unavailable")
            return address

        def stage(index, *args):
            e.api.oidnSyncDevice(e.device)
            e._check()
            status = e.kernel.glassStage(index,w,h,*args,*([None]*(7-len(args))))
            if status:
                raise RuntimeError(f"CUDA glass stage {index} failed with error {status}")

        if fused:
            reflected, guided, export = fused
            e.kernel.glassStage.argtypes = [ct.c_int]*3 + [ct.c_void_p]*7
            stage(0, ptr("color"), ptr("reflection_input",3,reflected), ptr("output"),
                  ptr("guided_output") if guided else None, ptr("branch1_path"+bank,3,paths[1]),
                  ptr("branch0_rgb"+bank), ptr("branch1_rgb"+bank))
        common = FieldArgs(w=w,h=h)
        if variance is not None:
            common.var = ptr("variance"+bank, 1, variance)
            common.residual = ptr("residual", 1)
        if glass is not None:
            common.glass = ptr("glass"+bank, 1, glass)
        if self.frame:
            common.coords = ptr("coords", 4)
            if variance is not None:
                common.oldVar = ptr("variance"+last, 1)
            if glass is not None:
                common.oldGlass = ptr("glass"+last, 1)
        results = []
        for i,(layer,path) in enumerate(zip(layers,paths)):
            f = FieldArgs.from_buffer_copy(common)
            f.mode = i+1 if len(layers)==2 else 3 if primary else 0
            prefix = f"branch{i}_"
            f.image = ptr(prefix+"rgb"+bank, 3, layer)
            if path is not None:
                f.path = ptr(prefix+"path"+bank, 3, None if fused and i else path)
            if not self.frame:
                results.append(prefix+"rgb"+bank if fused else layer)
                continue
            if fused and i==0:
                f.flow = ptr("optical",4)
                stage(1, f.image, ptr(prefix+"rgb"+last), f.flow, ptr("pyramids",6))
            elif f.mode in (0,1):
                now, then = guide(layer), guide(previous[i])
                optical = np.concatenate((flow(now,then), flow(then,now)),axis=2)
                f.flow = ptr("optical",4,optical)
            if path is not None:
                f.oldPath = ptr(prefix+"path"+last)
            f.prior = ptr(prefix+"rgb"+last)
            f.old = f.prior if self.frame==1 else ptr(prefix+"filtered"+last)
            dst = prefix+"filtered"+bank
            f.out = ptr(dst)
            e.api.oidnSyncDevice(e.device)
            e._check()
            status = e.kernel.temporalField(ct.byref(f))
            if status:
                raise RuntimeError(f"CUDA history failed with error {status}")
            results.append(dst if fused else e._download(dst))
        if fused:
            stage(2,ptr(results[0]),ptr(results[1]),ptr("combined"))
            combined = e._download("combined")
            outputs = tuple(e._download(key) for key in results) if export else None
            self.frame += 1
            return combined, outputs
        self.frame += 1
        return tuple(results)


class DielectricHistory:
    """Independent temporal recurrences. Only the display/output adds them."""
    def __init__(self):
        self.previous = self.filtered = self.paths = self.variance = self.glass = None

    def update(self, rgb, reflected, current, variance, transmission_path, reflection_path, glass, gpu=None):
        paths = (transmission_path, reflection_path)
        layers = split_spatial(rgb, reflected, current, reflection_path)
        filtered = gpu.update(layers, self.previous, paths, variance, glass) if gpu else None
        if filtered is None and self.previous is None:
            filtered = layers
        elif filtered is None:
            filtered = tuple(temporal(layers[i], self.previous[i], self.filtered[i],
                                      variance, self.variance, paths[i], self.paths[i],
                                      reflection_only=(i == 1),
                                      glass=glass if i == 0 else None,
                                      previous_glass=self.glass if i == 0 else None) for i in range(2))
        self.previous, self.filtered = layers, filtered
        self.paths, self.variance, self.glass = paths, variance, glass
        return filtered[0] + filtered[1]


def preview(rgb, camera):
    # Viewing transform only. The EXR files contain neither exposure nor gain.
    x = np.maximum(rgb, 0) * (1.25 / 1.2 * 2 ** (camera.get("exposureComp", 0) - camera["exposureEV100"]))
    v = np.clip(x * (2.51*x + 0.03) / (x * (2.43*x + 0.59) + 0.14), 0, 1)
    srgb = np.where(v < 0.0031308, 12.92*v, 1.055*v**(1/2.4) - 0.055)
    return np.rint(255 * srgb[:, :, ::-1]).astype(np.uint8)

def decode_branch_stats(plane, samples):
    variance = plane[..., :2]
    count = -1 - plane[..., 2:]
    if not (np.isfinite(plane).all() and (variance >= 0).all() and
            (count >= 0).all() and (count == np.floor(count)).all() and
            (count.sum(axis=2) <= samples).all()):
        raise ValueError("Invalid dielectric variance or sample count")
    return variance, count


def decode_branch_prior(plane, samples, first):
    """Validate matched support (actual counts) and odds before local updates."""
    if not (plane[..., 3] == -1).all():
        raise ValueError("Incomplete branch history readback")
    prior = plane[..., :3]
    validate_branch_prior(prior, samples, first)
    return prior


def validate_branch_prior(prior, samples, first):
    n = prior[..., :2]
    odds = prior[..., 2]
    if not (np.isfinite(prior).all()
            and (n >= 0).all() and (np.floor(n) == n).all()
            and (n.sum(axis=2) <= samples * 9).all()
            and ((odds >= .25) & (odds <= 4)).all()):
        raise ValueError("Invalid previous-frame branch statistics")
    if first and (n.any() or (odds != 1).any()):
        raise ValueError("Branch history was not reset")


def decode_pixel_budget(plane, average, *, indirect=False):
    if not (plane[..., 3] == -1).all():
        raise ValueError("Incomplete pixel budget readback")
    validate_pixel_budget(plane[..., :3], average, indirect=indirect)
    return plane[..., :3]


def validate_pixel_budget(rgb, average, *, indirect=False):
    n, sd, probe = rgb.transpose(2, 0, 1)
    if indirect:
        shift = min(average // 2, 128 - average)
        if not 2 <= average <= 127 or (np.abs(n-average) > shift).any():
            raise ValueError("Indirect budget exceeds transfer cap")
    expected = 0 if indirect else max(2, min(average // 4, 4))
    if not (np.isfinite(rgb).all() and (sd >= 0).all()
            and (probe == expected).all() and (n == np.floor(n)).all()
            and (n > probe).all() and (n <= 128).all()
            and int(n.sum(dtype=np.float64)) == n.size * average):
        raise ValueError("Invalid adaptive pixel budget or incomplete readback")


def main(engine, stack):
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    parser.add_argument("width", type=int)
    parser.add_argument("height", type=int)
    parser.add_argument("scene", type=Path)
    parser.add_argument("--fps", type=float, required=True)
    parser.add_argument("--samples", type=int, required=True)
    parser.add_argument("--branch-stats", choices=("fresnel", "uniform", "stratified", "adaptive", "temporal"))
    parser.add_argument("--split-dielectric", action="store_true")
    parser.add_argument("--primary-motion", action="store_true")
    parser.add_argument("--foliage-taa", action="store_true")
    parser.add_argument("--path-guide", action="store_true")
    parser.add_argument("--variance-guide", action="store_true")
    parser.add_argument("--firefly-sigma", type=float, default=0.)
    parser.add_argument("--oidn-guides", action="store_true")
    parser.add_argument("--adaptive-pixels", action="store_true")
    parser.add_argument("--indirect-budget", action="store_true")
    parser.add_argument("--raw-only", action="store_true")
    parser.add_argument("--preview", action="store_true")
    parser.add_argument("--oidn-device", choices=("auto", "cpu", "cuda"), default="auto")
    parser.add_argument("--temporal-device", choices=("auto", "cpu", "cuda", "cuda-float"), default="auto")
    parser.add_argument("--glass-flow", choices=("auto","cpu","cuda"), default="auto")
    parser.add_argument("--combined-only", action="store_true")
    parser.add_argument("--compression", choices=("zip","zips","none","piz","rle"), default="zip")
    parser.add_argument("--stream-job", type=Path)
    args = parser.parse_args()
    if args.firefly_sigma and (not 0 < args.firefly_sigma <= 100 or not args.oidn_guides
                               or args.raw_only or args.split_dielectric):
        parser.error("--firefly-sigma requires guided, unsplit denoising and a value in (0,100]")
    required = args.temporal_device.startswith("cuda")
    eligible = (args.primary_motion or args.split_dielectric or args.variance_guide or args.path_guide)
    eligible = eligible and not args.raw_only and args.oidn_device != "cpu"
    if required and not eligible:
        parser.error("CUDA history requires CUDA OIDN and motion or variance guides")
    resident = False
    fields = None
    if eligible and args.temporal_device != "cpu":
        try:
            resident = args.primary_motion and not args.variance_guide
            engine.start_primary(compact=resident and args.temporal_device != "cuda-float")
            if not resident:
                fields = FieldHistory(engine, required)
        except (OSError, AttributeError):
            if required:
                raise
            resident = False
    fused = (args.split_dielectric and fields is not None and args.glass_flow != "cpu"
             and hasattr(engine.kernel, "glassStage"))
    if args.glass_flow == "cuda" and not fused:
        parser.error("CUDA glass flow requires split dielectric CUDA history")
    engine.backend = args.oidn_device
    root = args.directory
    camera = json.loads(args.scene.read_text(encoding="utf-8-sig"))["camera"]
    raw, filtered = root / "raw", root / "denoised"
    raw.mkdir(exist_ok=True)
    if not args.raw_only:
        filtered.mkdir(exist_ok=True)
    job = json.loads(args.stream_job.read_text(encoding="utf-8-sig")) if args.stream_job else None
    if job:
        frames = [root / f"frame_{i:06d}.rgba32f" for i in range(job["start"], job["start"]+job["frames"])]
    else:
        frames = sorted(root.glob("frame_*.rgba32f"), key=lambda p: int(p.stem.split("_")[1]))
    if not frames:
        raise ValueError("No float frames")
    info = dict(scene=args.scene.stem, fps=args.fps, samples=args.samples, width=args.width,
                height=args.height, shutterAngle=camera.get("shutterAngle"), frames=len(frames),
                start=int(frames[0].stem.split("_")[1]), encoding="scene-linear RGB float32")
    if args.branch_stats:
        if not args.split_dielectric:
            parser.error("--branch-stats requires --split-dielectric")
        if args.branch_stats == "temporal":
            (root / "branch_prior").mkdir(exist_ok=True)
            info["branchPrior"] = "RGB = matched previous R count, T count, initial odds multiplier"
        info["dielectricSampling"] = args.branch_stats
        info["branchStats"] = "RGB = sample variance of conditional luminance, count, count >= 2"
        for directory in ("reflection_stats", "transmission_stats"):
            (root / directory).mkdir(exist_ok=True)
    previous_endpoint = previous_path = previous_reflection = None
    if args.primary_motion:
        if args.path_guide:
            parser.error("Primary and specular motion share one plane")
        from primary_motion import primary_motion, decode_foliage
        previous_depth = previous_foliage = None
        info["foliageTAA"] = args.foliage_taa
        for folder in ("primary_motion", "depth"):
            (root / folder).mkdir(exist_ok=True)
        info["primaryMotion"] = "previous-current dx, dy (pixels), bilinear depth confidence"
        info["depth"] = "central ray distance (m), -1 sky"
    if args.split_dielectric:
        if not args.path_guide:
            parser.error("--split-dielectric requires --path-guide")
        split = DielectricHistory()
        info["dielectric"] = "primary reflection + residual transmission, separate histories"
        for directory in ("reflection_motion", "reflection_raw", "transmission_raw", "glass_id"):
            (root / directory).mkdir(exist_ok=True)
        if not args.raw_only and not args.combined_only:
            for directory in ("reflection_filtered", "transmission_filtered"):
                (root / directory).mkdir(exist_ok=True)
    if args.path_guide:
        from specular_motion import path_motion
        motion_dir = root / ("transmission_motion" if args.split_dielectric else "specular_motion")
        motion_dir.mkdir(exist_ok=True)
        info["specularMotion"] = "RGB = previous-current dx, dy (pixels), confidence (-1 optical, 0 reject)"
    if args.oidn_guides:
        info["surfaceFilter"] = "export only" if args.raw_only else "OIDN HDR color + cleanAux, 50/50 before temporal"
        info["surfaceGuides"] = "Primary albedo and world normal, sample averages, zero on miss"
        for folder in ("albedo", "normal"):
            (root / folder).mkdir(exist_ok=True)
    if args.variance_guide:
        info["normalVariance"] = "normal_variance/frame_NNNNNN.exr (float32, primary, [0,0.25])"
    if args.indirect_budget:
        args.adaptive_pixels = True
    if args.adaptive_pixels:
        (root / "pixel_budget").mkdir(exist_ok=True)
        info["adaptivePixels"] = ("RGB = total spp, previous indirect log-RGB standard deviation, zero pilot spp"
                                  if args.indirect_budget else
                                  "RGB = total spp, pilot log2(1+Y) standard deviation, pilot spp")

    previous = history = previous_variance = None
    guides = root / "normal_variance"
    if args.variance_guide:
        guides.mkdir(exist_ok=True)
    count = 5 if args.branch_stats else 4 if args.split_dielectric else 2 if args.path_guide or args.primary_motion else 1
    if args.branch_stats == "temporal":
        count = 6
    shape = (count + 2*int(args.oidn_guides) + int(args.adaptive_pixels), args.height, args.width, 4)
    from functools import partial
    write_float = partial(save_exr, compression=args.compression)
    half = bool(job and job.get("half"))
    info["compression"] = args.compression
    encode_times = [] if job and "--gpu-timing" in job["command"] else None
    if job and job.get("syncMapped"):
        write_float, info["floatEncoder"] = sync_float_encoder(args.compression, job["threads"], encode_times)
    if half:
        threads = min(os.cpu_count() or 1, job.get("threads",8))
        write_half, info["halfEncoder"] = half_encoder(args.compression, job["workers"], threads)
        info["exrThreads"] = threads if info["halfEncoder"] == "OpenEXR" else None
        info["encoding"] = "scene-linear RGB float16 (raw and denoised); auxiliary float32"
    stream = writer = None
    if job:
        from exr_stream import ExrWriter, FrameStream
        borrow = bool(job.get("gpuCheck") and shape[0]==1 and
                      (job["workers"]==1 or (job["workers"]==2 and "--exr-pipeline" in job["command"])) and
                      args.raw_only and not args.preview and not args.variance_guide and len(frames)>1)
        stream = stack.enter_context(FrameStream(job, shape, args.variance_guide, borrow))
        info["sharedColorViews"] = borrow
        info["sharedSlots"] = stream.slots
        if half:
            info["gpuCheckedGroups"] = stream.checks
            write_raw_half = partial(write_half, gpu_checked=bool(stream.checks))
            verify_output = borrow and "--verify-exr-copy" in job["command"]
            if verify_output:
                write_raw_half = partial(verify_half_output, write_raw_half)
        if not job.get("syncMapped"):
            writer = ExrWriter(job["workers"])
            stack.callback(writer.close)

    def save(path, image):
        if writer:
            writer.submit(write_float, path, image)
        else:
            write_float(path, image)

    for frame in frames:
        name = frame.stem + ".exr"
        if half:
            color, marker, planes = stream.read()
            writer.submit(write_raw_half, raw / name,
                          (color, color.copy()) if verify_output else color, owned=True)
            if stream.borrow:
                # submit() has joined the oldest job when full before queuing this one.
                stream.release()
            rgb = None
            if not args.raw_only or args.preview or args.split_dielectric:
                rgb = np.ascontiguousarray(color.transpose(1,2,0), dtype=np.float32)
            del color
        else:
            planes = stream.read() if stream else np.fromfile(frame, "<f4").reshape(shape)
            marker = planes[0, ..., 3]
            rgb = np.ascontiguousarray(planes[0, ..., :3])
        surface = None
        if args.oidn_guides:
            surface = decode_surface_guides(np.asarray(planes[count:count+2]))
            for folder, image in zip(("albedo", "normal"), surface):
                save(root / folder / (frame.stem + ".exr"), image)
        budget = args.samples
        if args.adaptive_pixels:
            allocation = decode_pixel_budget(planes[-1], args.samples, indirect=args.indirect_budget)
            budget = allocation[..., 0]
            save(root / "pixel_budget" / (frame.stem + ".exr"), allocation)
        path = None
        if args.primary_motion:
            record, foliage = decode_foliage(planes[1]) if args.foliage_taa else (planes[1], None)
            path = primary_motion(record, previous_depth, foliage, previous_foliage)
            previous_foliage = foliage
            previous_depth = record[..., 2].copy()
            depth_file = root / "depth" / (frame.stem + ".exr")
            save(depth_file, previous_depth)
            save(root / "primary_motion" / (frame.stem + ".exr"), path)
        if args.path_guide:
            path = path_motion(planes[1], previous_endpoint)
            previous_endpoint = planes[1].copy()
            save(motion_dir / (frame.stem + ".exr"), path)
        variance = None
        if args.variance_guide:
            variance = decode_variance(marker)
            save(guides / (frame.stem + ".exr"), variance)
        elif not half and not (marker == 1).all():
            raise ValueError(f"Incomplete GPU output in {frame}")
        if args.split_dielectric:
            glass = planes[3][..., 3] - 1
            if not ((glass >= 0) & (glass < 2**24) & (glass == np.floor(glass))).all():
                raise ValueError(f"Incomplete dielectric readback in {frame}")
            save(root / "glass_id" / name, glass)
            reflection_path = path_motion(planes[2], previous_reflection)
            previous_reflection = planes[2].copy()
            reflected = np.ascontiguousarray(planes[3][..., :3])
            save(root / "reflection_motion" / name, reflection_path)
            save(root / "reflection_raw" / name, reflected)
            save(root / "transmission_raw" / name, rgb - reflected)
        if args.branch_stats:
            variances, counts = decode_branch_stats(planes[4], budget)
            for i, directory in enumerate(("reflection_stats", "transmission_stats")):
                n = counts[..., i]
                save(root / directory / name, np.stack((variances[..., i], n, n >= 2), axis=2))
        if args.branch_stats == "temporal":
            prior = decode_branch_prior(planes[5], 128 if args.adaptive_pixels else args.samples, frame == frames[0])
            save(root / "branch_prior" / name, prior)
        if not half:
            save(raw / name, rgb)
        if args.firefly_sigma:
            rgb = suppress_fireflies(rgb, surface, args.firefly_sigma)
        output = rgb
        if not args.raw_only:
            if fused:
                try:
                    output, branches = fields.glass_frame(rgb, reflected, surface, (path,reflection_path),
                                                          variance,glass,not args.combined_only)
                except RuntimeError as exc:
                    if required or args.glass_flow == "cuda" or fields.frame:
                        raise
                    import warnings
                    warnings.warn(f"Using CPU glass flow: {exc}", RuntimeWarning)
                    fused = False
                    fields = None
                    engine.__exit__(None,None,None)
                    engine.kernel = None
            if resident:
                try:
                    output = engine.resolve_primary(rgb, surface, path)
                    # Keep the already downloaded final image for mid-run fallback.
                    # Geometric primary reprojection does not use previous spatial RGB.
                    history, previous_path = output, path
                except RuntimeError as exc:
                    if required:
                        raise
                    import warnings
                    warnings.warn(f"Using CPU temporal history: {exc}", RuntimeWarning)
                    engine.__exit__(None, None, None)
                    engine.kernel = None
                    engine.compact = False
                    resident = False
            if not resident and not fused:
                current = engine.filter_frame(rgb, surface)
            if args.split_dielectric:
                if not fused:
                    output = split.update(rgb, reflected, current, variance, path, reflection_path, glass, fields)
                    branches = split.filtered
                if not args.combined_only:
                    save(root / "transmission_filtered" / name, branches[0])
                    save(root / "reflection_filtered" / name, branches[1])
            elif not resident:
                result = fields.update((current,), (previous,), (path,), variance,
                                       primary=args.primary_motion) if fields else None
                output = result[0] if result else current if history is None else temporal(
                    current, previous, history, variance, previous_variance, path, previous_path,
                    primary=args.primary_motion)
                previous_path = path
                previous, history, previous_variance = current, output, variance
            if half:
                if not (np.abs(output) <= 65504).all():
                    raise ValueError("Denoised image outside HALF range. Retry without -ExrHalf.")
                writer.submit(write_half, filtered / name,
                              np.ascontiguousarray(output.transpose(2,0,1), dtype=np.float16), owned=True)
            else:
                save(filtered / name, output)
        if args.preview and not cv.imwrite(str(frame.with_suffix(".png")), preview(output, camera)):
            raise OSError(frame)
    if stream:
        info["producerJoinMs"] = stream.finish()
        if writer:
            writer.finish()
        if half and verify_output:
            info["verifiedRawExrFrames"] = stream.count
        info["asyncExr"] = not job.get("syncMapped",False)
        info["syncMapped"] = bool(job.get("syncMapped"))
        if info["syncMapped"]:
            info["syncBatch"] = job.get("syncBatch",1)
        info["exrWorkers"] = job["workers"]
        info["readbackBytesPerFrame"] = stream.size
    if encode_times:
        import csv
        with (root/"exr_write.csv").open("w",encoding="utf8",newline="") as fp:
            writer_csv = csv.writer(fp)
            writer_csv.writerow(("file","encode_ms","write_ms","bytes"))
            writer_csv.writerows(encode_times)
    if args.split_dielectric:
        info["glassFlow"] = "none" if args.raw_only else "cuda-lk" if fused else "cpu-farneback"
        info["filteredBranches"] = not (args.raw_only or args.combined_only)
    info["temporalDevice"] = "none" if args.raw_only else "cuda" if resident or (fields and fields.enabled) else "cpu"
    info["halfGuideTransfer"] = bool(resident and engine.compact and args.oidn_guides)
    info["cudaUploadBytes"] = engine.uploaded
    info["cudaDownloadBytes"] = engine.downloaded
    info["oidnDevice"] = engine.active
    (root / "sequence.json").write_text(json.dumps(info, indent=2), encoding="utf8")
    # Only discard transient readbacks after all requested files were written.
    if not stream:
        for frame in frames:
            frame.unlink()


if __name__ == "__main__":
    with SpatialFilter() as engine, ExitStack() as stack:
        main(engine, stack)
