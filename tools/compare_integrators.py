"""Compare raw HDR estimators against the same finite-sample reference."""
import argparse
import csv
import json
from pathlib import Path

from compare_sequences import cv, errors, np, preview, read, sequence


def metadata(folder):
    return json.loads((folder / "run.json").read_text(encoding="utf-8-sig"))


def main(root):
    reference = root / "reference"
    config = metadata(reference)
    camera = json.loads((reference / "scene.json").read_text(encoding="utf-8-sig"))["camera"]
    refs = sequence(reference / "raw")
    rows, panels = [], []
    for folder in sorted(root.glob("*-*")):
        if not (folder / "run.json").exists():
            continue
        run = metadata(folder)
        frames = sequence(folder / "raw")
        if (frames.keys() != refs.keys() or run["inputs"] != config["inputs"] or
                any(run[k] != config[k] for k in ("fps", "backend", "width", "height"))):
            raise ValueError(f"Incompatible run {folder}")
        prior = None
        stats = []
        for i in sorted(refs):
            image, target = read(frames[i]), read(refs[i])
            metrics, prior = errors(image, target, prior)
            metrics["mean_rgb"] = float(image.mean(dtype=np.float64))
            metrics["reference_mean_rgb"] = float(target.mean(dtype=np.float64))
            stats.append(metrics)
        row = {key: run[key] for key in ("integrator","seed","samples","renderProcessMs")}
        for key in stats[0]:
            values = [s[key] for s in stats if s[key] is not None]
            row[key] = float(np.mean(values)) if values else None
        rows.append(row)
        if run["seed"] == rows[0]["seed"]:
            panels.append((run["integrator"], image))
    if not rows:
        raise ValueError("No candidates")
    with (root / "metrics.csv").open("w", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=rows[0].keys())
        writer.writeheader()
        writer.writerows(rows)
    views = []
    for label, image in panels + [("reference", target)]:
        view = cv.copyMakeBorder(preview(image, camera), 30, 0, 0, 0, cv.BORDER_CONSTANT)
        cv.putText(view, label, (9, 20), cv.FONT_HERSHEY_SIMPLEX, .5, (240,)*3, 1, cv.LINE_AA)
        views.append(view)
    if not cv.imwrite(str(root / "comparison.png"), np.hstack(views)):
        raise OSError(root)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    main(parser.parse_args().root)
