"""Compare denoisers on matched linear EXR sequences without rerendering."""
import argparse
import csv
import hashlib
import json
from pathlib import Path

from hdr_sequence import check_variance, cv, np, preview, save_exr, spatial, temporal


def sequence(folder):
    frames = {}
    for path in folder.glob("frame_*.exr"):
        index = int(path.stem[6:])
        if index in frames:
            raise ValueError(f"Duplicate frame {index}")
        frames[index] = path
    if not frames or len(frames) != max(frames) - min(frames) + 1:
        raise ValueError(f"Expected contiguous frame_NNNNNN.exr files in {folder}")
    return frames


def read(path):
    image = cv.imread(str(path), cv.IMREAD_UNCHANGED)
    if (image is None or image.ndim != 3 or image.shape[2] != 3 or
            image.dtype != np.float32 or not np.isfinite(image).all()):
        raise ValueError(f"Expected finite float RGB: {path}")
    return np.ascontiguousarray(image[:, :, ::-1])


def log_rgb(image):
    return np.log1p(np.maximum(image, 0))


def errors(image, ref, previous):
    if image.shape != ref.shape:
        raise ValueError("Resolution mismatch")
    residual = log_rgb(image) - log_rgb(ref)
    metrics = dict(
        linear_mae=float(np.abs(image - ref).mean(dtype=np.float64)),
        log_mae=float(np.abs(residual).mean(dtype=np.float64)),
        delta_log_mae=None if previous is None else
            float(np.abs(residual - previous).mean(dtype=np.float64)))
    return metrics, residual


def compare(source, reference, output, ev, use_oidn, variance_dir=None, motion_dir=None):
    frames, refs = sequence(source), sequence(reference)
    if frames.keys() != refs.keys():
        raise ValueError("Source and reference frame numbers differ")
    manifests = [folder.parent / "run.json" for folder in (source, reference)]
    if all(p.exists() for p in manifests):
        a, b = (json.loads(p.read_text(encoding="utf-8-sig")) for p in manifests)
        for key in ("fps", "start", "frames", "width", "height"):
            if a[key] != b[key]:
                raise ValueError(f"Incompatible {key}")
        if a["inputs"][0]["sha256"] != b["inputs"][0]["sha256"]:
            raise ValueError("Scene JSON differs between input and reference")
    if use_oidn and not (Path(__file__).parent / "oidn/bin/OpenImageDenoise.dll").exists():
        raise RuntimeError("Install OIDN or use --no-oidn for raw + temporal")
    guides = sequence(variance_dir) if variance_dir else None
    if guides and guides.keys() != frames.keys():
        raise ValueError("Variance guide frame numbers differ")
    paths = sequence(motion_dir) if motion_dir else None
    if paths and paths.keys() != frames.keys():
        raise ValueError("Specular motion frame numbers differ")
    previous_v = previous_path = None
    output.mkdir(parents=True, exist_ok=False)
    methods = ["raw", "temporal"]
    if use_oidn:
        methods += ["spatial", "spatial_temporal"]
    if guides:
        methods.append("guided_temporal")
        if use_oidn:
            methods.append("spatial_guided_temporal")
    if paths:
        methods.append("path_temporal")
        if use_oidn:
            methods.append("spatial_path_temporal")
    for method in methods[1:]:
        (output / method).mkdir()
    previous, history, residuals, rows = {}, {}, {}, []
    camera = dict(exposureEV100=ev)
    for i in sorted(frames):
        raw, ref = read(frames[i]), read(refs[i])
        images = {"raw": raw}
        if use_oidn:
            images["spatial"] = spatial(raw)
        if guides:
            v = cv.imread(str(guides[i]), cv.IMREAD_UNCHANGED)
            check_variance(v, raw.shape[:2])
        if paths:
            path = read(paths[i])
        for name in list(images):
            result = "temporal" if name == "raw" else "spatial_temporal"
            current = images[name]
            history[name] = current if name not in previous else temporal(current, previous[name], history[name])
            if guides:
                key = "guided_temporal" if name == "raw" else "spatial_guided_temporal"
                history[key] = current if previous_v is None else temporal(
                    current, previous[name], history[key], v, previous_v)
                images[key] = history[key]
            if paths:
                key = "path_temporal" if name == "raw" else "spatial_path_temporal"
                history[key] = current if previous_path is None else temporal(
                    current, previous[name], history[key], v if guides else None, previous_v,
                    path, previous_path)
                images[key] = history[key]
            previous[name] = current
            images[result] = history[name]
        if guides:
            previous_v = v
        if paths:
            previous_path = path
        for method in methods:
            image = images[method]
            stats, residuals[method] = errors(image, ref, residuals.get(method))
            rows.append(dict(frame=i, method=method, **stats))
            if method != "raw":
                save_exr(output / method / frames[i].name, image)
        if i == max(frames):
            panels = []
            for label, image in [*[(key, images[key]) for key in methods], ("reference", ref)]:
                view = preview(image, camera)
                scale = min(1., 400 / view.shape[1])
                view = cv.resize(view, None, fx=scale, fy=scale, interpolation=cv.INTER_AREA)
                view = cv.copyMakeBorder(view, 32, 0, 0, 0, cv.BORDER_CONSTANT)
                cv.putText(view, label, (8, 21), cv.FONT_HERSHEY_SIMPLEX, .48, (240,)*3, 1, cv.LINE_AA)
                panels.append(view)
            if not cv.imwrite(str(output / "comparison.png"), np.hstack(panels)):
                raise OSError(output)
    with (output / "metrics.csv").open("w", newline="") as file:
        writer = csv.DictWriter(file, fieldnames=rows[0].keys())
        writer.writeheader()
        writer.writerows(rows)
    summary = {}
    for method in methods:
        summary[method] = {}
        for metric in ("linear_mae", "log_mae", "delta_log_mae"):
            values = [r[metric] for r in rows if r["method"] == method and r[metric] is not None]
            summary[method][metric] = sum(values) / len(values) if values else None
    result = dict(source=str(source.resolve()), reference=str(reference.resolve()), frames=len(frames),
                  previewEV=ev, opencv=cv.__version__, numpy=np.__version__, mean=summary,
                  filterSHA256=hashlib.sha256(Path(__file__).with_name("hdr_sequence.py").read_bytes()).hexdigest())
    (output / "summary.json").write_text(json.dumps(result, indent=2, allow_nan=False), encoding="utf-8")
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("reference", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--ev", type=float, default=3.0)
    parser.add_argument("--motion-dir", type=Path)
    parser.add_argument("--variance-dir", type=Path)
    parser.add_argument("--no-oidn", action="store_true")
    args = parser.parse_args()
    compare(args.source, args.reference, args.output, args.ev, not args.no_oidn, args.variance_dir, args.motion_dir)
