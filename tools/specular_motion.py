"""Invert dense pinhole path endpoints in pixel space, without a virtual-plane assumption."""
import numpy as np
import cv2 as cv


def check_paths(paths):
    if paths.ndim != 3 or paths.shape[-1] != 4 or paths.dtype != np.float32:
        raise ValueError("Expected float32 XYZ and path key")
    key = paths[..., 3]
    if not (np.isfinite(paths).all() and
            ((key == -1) | (key == -2) |
             ((key >= 1) & (key <= 8388608) & (key == np.floor(key)))).all()):
        raise ValueError("Incomplete path guide")


def dot(a, b):
    return np.einsum("ij,ij->i", a, b)


def inverse(src, dst, seed=None):
    """Return offsets and confidence. Negative confidence marks ordinary pixels."""
    h, w = src.shape[:2]
    result = np.zeros((h, w, 3), np.float32)
    result[..., 2][src[..., 3] == -1] = -1
    active = src[..., 3] > 0
    if seed is not None:
        active &= seed[..., 2] == 0
    y, x = np.nonzero(active)
    # Bound temporary storage for close-ups and large mirrors.
    for start in range(0, len(x), 65536):
        j, i = y[start:start+65536], x[start:start+65536]
        target = src[j, i]
        xy = np.column_stack((i, j)).astype(np.float32)
        pos = xy.copy()
        if seed is not None:
            pos += seed[j, i, :2]
        valid = np.ones(len(i), bool)
        for _ in range(4):
            u, v = np.rint(pos).astype(np.int32).T
            valid &= (u > 0) & (v > 0) & (u < w-1) & (v < h-1)
            if not valid.any():
                break
            u, v = u.clip(1, w-2), v.clip(1, h-2)
            center = dst[v, u]
            left, right = dst[v, u-1], dst[v, u+1]
            top, bottom = dst[v-1, u], dst[v+1, u]
            valid &= center[:, 3] == target[:, 3]

            def derivative(lo, hi):
                same_lo = lo[:, 3] == target[:, 3]
                same_hi = hi[:, 3] == target[:, 3]
                valid[:] &= same_lo | same_hi
                # One-sided at route boundaries, central in the interior.
                return np.where((same_lo & same_hi)[:, None], (hi[:, :3]-lo[:, :3])*.5,
                                np.where(same_hi[:, None], hi[:, :3]-center[:, :3],
                                         center[:, :3]-lo[:, :3]))

            a, b = derivative(left, right), derivative(top, bottom)
            d = target[:, :3] - center[:, :3]
            aa, ab, bb = dot(a, a), dot(a, b), dot(b, b)
            ad, bd = dot(a, d), dot(b, d)
            det = aa*bb - ab*ab
            valid &= det > np.maximum(1e-30, 1e-5*(aa+bb)**2)
            det = np.where(valid, det, 1)
            step = np.column_stack((bb*ad-ab*bd, aa*bd-ab*ad)) / det[:, None]
            pos = np.column_stack((u, v)).astype(np.float32) + np.where(valid[:, None], step, 0)
            valid &= np.max(np.abs(pos-xy), axis=1) <= 24
            if not np.any(valid & (np.max(np.abs(step), axis=1) > .501)):
                break
        if not valid.any():
            continue
        residual = d - a*step[:, :1] - b*step[:, 1:]
        error = dot(residual, residual) / np.maximum(aa+bb, 1e-20)
        valid &= (error < .09) & (np.max(np.abs(step), axis=1) <= .501)
        result[j[valid], i[valid], :2] = (pos-xy)[valid]
        result[j[valid], i[valid], 2] = np.exp(-8 * error[valid])
    return result


def solve(src, dst):
    # A stationary endpoint on a thin silhouette needs no spatial derivative.
    exact = (src[..., 3] > 0) & np.all(src == dst, axis=2)
    if not np.any((src[..., 3] > 0) & ~exact):
        field = np.zeros((*exact.shape, 3), np.float32)
        field[..., 2] = np.where(src[..., 3] == -1, -1, exact)
        return field
    field = inverse(src, dst)
    field[exact] = (0, 0, 1)
    # The first guess may be on the wrong side of a moving silhouette.
    # Neighbors only initialize the new search. All route checks still apply.
    good = (field[..., 2] > 0).astype(np.float32)
    if good.any() and np.any((src[..., 3] > 0) & (field[..., 2] == 0)):
        seed = field.copy()
        count = cv.blur(good, (11, 11))
        seed[..., :2] = cv.blur(field[..., :2], (11, 11)) / np.maximum(count[..., None], 1e-5)
        retry = inverse(src, dst, seed)
        found = retry[..., 2] > 0
        field[found] = retry[found]
    return field


def path_motion(current, previous):
    check_paths(current)
    if previous is None:
        result = np.zeros((*current.shape[:2], 3), np.float32)
        result[..., 2][current[..., 3] == -1] = -1
        return result
    if previous.shape != current.shape:
        raise ValueError("Path guide dimensions changed")
    check_paths(previous)
    back = solve(current, previous)
    forward = solve(previous, current)
    y, x = np.indices(back.shape[:2], dtype=np.float32)
    x += back[..., 0]
    y += back[..., 1]
    reverse = cv.remap(forward, x, y, cv.INTER_LINEAR)
    error = np.sum((reverse[..., :2]+back[..., :2])**2, axis=2)
    # All contributing texels must represent the same route, including diagonals.
    key = current[..., 3]
    for u in (np.floor(x), np.ceil(x)):
        for v in (np.floor(y), np.ceil(y)):
            error[previous[v.astype(int), u.astype(int), 3] != key] = 1
    confidence = back[..., 2] * reverse[..., 2].clip(0, 1) * np.exp(-4*error)
    back[..., 2] = np.where(key == -1, -1, np.where(error < .25, confidence, 0))
    return back
