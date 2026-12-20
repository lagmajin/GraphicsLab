"""Camera motion for static geometry. Depth in meters, -1 denotes sky."""
import numpy as np


def decode_foliage(record):
    """Restore the positive expected distance and extract the cutout label."""
    flagged = (record[..., 2] > 0) & (record[..., 3] < 0)
    clean = record.copy()
    clean[..., 3][flagged] *= -1
    return clean, flagged


def primary_motion(record, previous_depth, foliage=None, previous_foliage=None):
    if (record.ndim != 3 or record.shape[-1] != 4 or record.dtype != np.float32
            or not np.isfinite(record).all()):
        raise ValueError("Invalid primary motion readback")
    dx, dy, depth, expected = record.transpose(2, 0, 1)
    if not (((depth > 0) | (depth == -1)).all()
            and ((expected == 0) | ((expected > 0) & (depth > 0))
                 | ((expected == -1) & (depth == -1))).all()):
        raise ValueError("Incomplete primary motion readback")
    result = np.zeros((*depth.shape, 3), np.float32)
    if previous_depth is None:
        return result
    if (previous_depth.shape != depth.shape or not np.isfinite(previous_depth).all()
            or not ((previous_depth > 0) | (previous_depth == -1)).all()):
        raise ValueError("Invalid previous depth")
    if foliage is not None or previous_foliage is not None:
        if any(a is None or a.shape != depth.shape or a.dtype != np.bool_
               for a in (foliage, previous_foliage)):
            raise ValueError("Expected matching current and previous foliage flags")
    height, width = depth.shape
    # A bilinear history sample can cross a foreground edge even when the
    # nearest previous depth matches. Test all taps with nonzero coverage.
    for start in range(0, height, 128):
        rows = slice(start, start+128)
        y, x = np.mgrid[start:min(height,start+128), :width].astype(np.float32)
        x += dx[rows]
        y += dy[rows]
        z = expected[rows]
        valid = (z != 0) & (x >= 0) & (x <= width-1) & (y >= 0) & (y <= height-1)
        x = np.clip(x, 0, width-1)
        y = np.clip(y, 0, height-1)
        i, j = x.astype(int), y.astype(int)
        support = np.zeros_like(z)
        for v, wy in ((j, 1-(y-j)), (np.minimum(j+1,height-1), y-j)):
            for u, wx in ((i, 1-(x-i)), (np.minimum(i+1,width-1), x-i)):
                old = previous_depth[v, u]
                if foliage is None:
                    error = np.abs(old-z) / np.maximum(.001, .025*z)
                    support += wx * wy * np.maximum(0, 1-error*error)
                else:
                    # Sloped leaf cards have larger subpixel depth gradients.
                    # Never count a nearby opaque surface as a matching leaf.
                    same = foliage[rows] == previous_foliage[v, u]
                    tolerance = np.where(foliage[rows], .045, .025).astype(np.float32)
                    error = np.abs(old-z) / np.maximum(.001, tolerance*z)
                    support += wx * wy * same * np.maximum(0, 1-error*error)
        # Reject mixed neighborhoods. Confidence falls off before the cutoff.
        result[rows, :, 2] = np.where(valid, np.clip((support-.75)*4, 0, 1), 0)
        result[rows, :, :2] = np.where(valid[..., None], record[rows, :, :2], 0)
    return result
