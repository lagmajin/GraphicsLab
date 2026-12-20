"""Measure total DX12 sequence wall time, sampled process memory and raw RGB error."""
import argparse
import csv
import json
import os
from pathlib import Path
import subprocess
import time

os.environ["OPENCV_IO_ENABLE_OPENEXR"] = "1"
import cv2 as cv
import numpy as np


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def run(args, folder, half, codec, workers, dedicated=False, pipeline=False, no_present=False):
    import psutil
    command = [args.shell, "-NoProfile", "-File", "tools/render_sequence.ps1",
               "-Scene", args.scene, "-Width", str(args.width), "-Height", str(args.height),
               "-Frames", str(args.frames), "-Samples", str(args.samples), "-StartFrame", "7",
               "-Seed", "317", "-Exr", "-AsyncExr", "-NoDenoise", "-FramesOnly",
               "-ProductTile", "16", "-GpuTiming", "-ExrCompression", codec,
               "-ExrWorkers", str(workers), "-OutDir", str(folder)]
    if half:
        command.append("-ExrHalf")
    if dedicated:
        command.append("-ExrCopyQueue")
    if half and args.exr_threads:
        command.extend(["-ExrThreads", str(args.exr_threads)])
    if no_present:
        command.append("-ExrNoPresent")
    if pipeline:
        command.append("-ExrPipeline")
    peak = private = 0
    start = time.perf_counter()
    with subprocess.Popen(command) as proc:
        owner = psutil.Process(proc.pid)
        while proc.poll() is None:
            try:
                memory = [p.memory_info() for p in owner.children(recursive=True)]
                peak = max(peak, sum(m.rss for m in memory))
                private = max(private, sum(m.private for m in memory))
            except psutil.Error:
                pass  # Process exited between the two queries.
            time.sleep(.04)
        if proc.returncode:
            raise subprocess.CalledProcessError(proc.returncode, command)
    metrics = dict(wall=time.perf_counter()-start, peakMiB=peak/2**20, privateMiB=private/2**20,
                   bytes=sum(p.stat().st_size for p in (folder/"raw").glob("*.exr")))
    (folder/"measurement.json").write_text(json.dumps(metrics), encoding="utf-8")


def quality(reference, folder):
    def frames(path):
        return sorted(f.name for f in (path/"raw").glob("*.exr"))

    names = frames(reference)
    if not names or names != frames(folder):
        raise ValueError("Frame set differs")
    maximum = squared = energy = 0.
    different = 0
    for name in names:
        x, y = [cv.imread(str(p/"raw"/name), -1) for p in (reference, folder)]
        if (x is None or y is None or x.shape != y.shape or x.dtype != np.float32
                or y.dtype != np.float32 or not np.isfinite(x).all() or not np.isfinite(y).all()):
            raise ValueError(f"Invalid EXR pair at {name}")
        different += int(np.count_nonzero(x.astype(np.float16) != y))
        error = x-y
        maximum = max(maximum, float(np.max(np.abs(error))))
        squared += float(np.sum(error*error, dtype=np.float64))
        energy += float(np.sum(x*x, dtype=np.float64))
    return dict(halfMismatch=different, maximum=maximum,
                relativeL2=(squared/energy)**.5 if energy else None)


def report(folder, reference):
    meta = read_json(folder/"run.json")
    seq = read_json(folder/"sequence.json")
    row = dict(trial=folder.name, precision="half" if meta["exrHalf"] else "float",
               codec=meta["exrCompression"], workers=meta["exrWorkers"],
               encoder=seq.get("halfEncoder", "OpenCV"),
               readbackBytes=seq["readbackBytesPerFrame"], sequenceMs=meta["sequenceProcessMs"],
               **read_json(folder/"measurement.json"))
    if meta["exrHalf"]:
        row.update(quality(reference, folder))
    else:
        row.update(halfMismatch=None, maximum=None, relativeL2=None)
    return row


def overlap(draws, transfers):
    """Estimated intersection of copy N and draw N+1, excluding final drain."""
    if len(draws) != len(transfers) or not draws:
        raise ValueError("Incomplete queue trace")
    for draw, packet in zip(draws, transfers):
        if draw["frame"] != packet["frame"]:
            raise ValueError("Timestamp frame mismatch")
    begin = np.array([float(r["copy_start_ms"]) for r in transfers])
    end = np.array([float(r["copy_end_ms"]) for r in transfers])
    start = np.array([float(r["draw_start_ms"]) for r in transfers])
    duration = np.array([float(r["total_ms"]) for r in draws])
    if (not np.isfinite([begin,end,start,duration]).all() or np.any(end < begin)
            or np.any(duration <= 0) or np.any(np.diff(start) <= 0)):
        raise ValueError("Invalid timestamps")
    visible = np.maximum(0, np.minimum(end[:-1], (start+duration)[1:])
                         - np.maximum(begin[:-1], start[1:]))
    total = (end-begin)[:-1].sum()
    return dict(copyMedianMs=float(np.median(end-begin)),
                overlapPct=float(100*visible.sum()/total) if total else None,
                intervalMedianMs=float(np.median(np.diff(start))) if len(start)>1 else None)


def equal_bytes(a, b):
    if a.stat().st_size != b.stat().st_size:
        return False
    with a.open("rb") as x, b.open("rb") as y:
        while True:
            block = x.read(1024*1024)
            if block != y.read(1024*1024):
                return False
            if not block:
                return True


def compare_queue(reference, folder, compare_writers=False):
    # Avoid decoding multiple gigabytes of identical files. Decode on any
    # byte difference because a metadata change need not change the pixels.
    meta = read_json(folder/"run.json")
    base = read_json(reference/"run.json")
    for key in ("scene","frames","start","samples","seed","width","height",
                "exrWorkers","exrCompression","exrHalf"):
        if key == "exrWorkers" and compare_writers:
            continue
        if meta[key] != base[key]:
            raise ValueError("Mismatched "+key)
    frames = range(meta["start"],meta["start"]+meta["frames"])
    expected = {f"frame_{i:06d}.exr" for i in frames}
    for path in (reference,folder):
        if {f.name for f in (path/"raw").glob("*.exr")} != expected:
            raise ValueError("Incomplete raw sequence")
    counts = dict(byteIdentical=0, changedFrames=0, changedComponents=0, peak=0.)
    for name in sorted(expected):
        a,b = reference/"raw"/name, folder/"raw"/name
        if a == b:
            continue
        if equal_bytes(a,b):
            counts["byteIdentical"] += 1
            continue
        x,y = cv.imread(str(a),-1), cv.imread(str(b),-1)
        if (x is None or y is None or x.shape != y.shape or not np.isfinite(x).all()
                or not np.isfinite(y).all()):
            raise ValueError("Invalid image pair "+name)
        changed = int(np.count_nonzero(x != y))
        counts["changedFrames"] += int(changed>0)
        counts["changedComponents"] += changed
        counts["peak"] = max(counts["peak"],float(np.max(np.abs(x-y))))
    return counts


def handoff_stats(rows, start, count):
    if [int(r["frame"]) for r in rows] != list(range(start,start+count)):
        raise ValueError("Invalid EXR handoff frame order")
    result = {}
    for key in ("slot_wait_ms","receiver_wait_ms","fence_wait_ms","host_copy_ms"):
        values = np.array([float(r[key]) for r in rows])
        if not np.isfinite(values).all() or (values<0).any():
            raise ValueError("Invalid EXR handoff timing")
        result[key] = float(values.sum())
    return result


def queue_report(folder, reference, compare_writers=False):
    meta = read_json(folder/"run.json")
    seq = read_json(folder/"sequence.json")
    def table(name):
        with (folder/name).open(encoding="utf-8-sig") as fp:
            return list(csv.DictReader(fp))
    timing = dict(copyMedianMs=None, overlapPct=None, intervalMedianMs=None)
    if (folder/"frame_transfer_gpu.csv").exists():
        draws = table("frame_capture_gpu.csv" if meta["gpuReplay"] else "frame_gpu.csv")
        if len(draws)!=meta["frames"]:
            raise ValueError("Missing GPU samples")
        timing = overlap(draws,table("frame_transfer_gpu.csv"))
    pipeline = meta.get("exrPipeline",False)
    stats = table("frame_publisher.csv")[0] if pipeline else None
    if stats and (int(stats["frames"]) != meta["frames"] or int(stats["slots"]) != 3):
        raise ValueError("Incomplete publisher stats")
    if meta.get("exrNoPresent") and (not stats or int(stats.get("skipped_presents", -1)) != meta["frames"]):
        raise ValueError("Expected every EXR capture to skip presentation")
    times = dict.fromkeys(("slot_wait_ms","receiver_wait_ms","fence_wait_ms","host_copy_ms"))
    if (folder/"frame_handoff.csv").is_file():
        times = handoff_stats(table("frame_handoff.csv"),meta["start"],meta["frames"])
        if stats and not np.isclose(times["slot_wait_ms"],float(stats["blocked_ms"]),rtol=2e-5):
            raise ValueError("Handoff totals do not match publisher")
    # Completion order can differ from frame order when several encoders run.
    stamps = sorted(p.stat().st_mtime_ns for p in (folder/"raw").glob("*.exr"))
    intervals = np.diff(stamps) / 1e6
    row = dict(trial=folder.name, reference=reference.name, frames=meta["frames"],
               noPresent=meta.get("exrNoPresent",False), workers=meta["exrWorkers"], sharedSlots=seq.get("sharedSlots"),
               exrThreads=seq.get("exrThreads"), pipeline=pipeline, stalls=int(stats["stalls"]) if stats else None,
               blockedMs=float(stats["blocked_ms"]) if stats else None,
               exrMedianMs=float(np.median(intervals)) if len(intervals) else None,
               exrP95Ms=float(np.percentile(intervals,95)) if len(intervals) else None,
               exrMaxMs=float(np.max(intervals)) if len(intervals) else None,
               width=meta["width"], height=meta["height"], samples=meta["samples"],
               queue=meta["exrCopyQueue"], readbackBytes=seq["readbackBytesPerFrame"],
               sequenceMs=meta["sequenceProcessMs"], **read_json(folder/"measurement.json"),
               **timing, **times, **compare_queue(reference,folder,compare_writers))
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--shell", default="pwsh")
    parser.add_argument("--scene", default="mixed_lights")
    parser.add_argument("--width", type=int, default=3840)
    parser.add_argument("--height", type=int, default=2160)
    parser.add_argument("--frames", type=int, default=6)
    parser.add_argument("--samples", type=int, default=4)
    parser.add_argument("--exr-threads", type=int, help="Fix OpenEXR HALF threads on both paths")
    parser.add_argument("--rounds", type=int, choices=range(1, 11), default=2)
    parser.add_argument("--codecs", nargs="+", choices=["piz","zip","none","zips","rle"],
                        default=["piz","zip","none"])
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--compare-present", action="store_true",
                      help="Compare the COPY pipeline with and without swap-chain presentation")
    mode.add_argument("--compare-writers", action="store_true",
                      help="Compare one and two writers on the three-slot COPY pipeline")
    mode.add_argument("--compare-pipeline", action="store_true",
                      help="Compare two-slot and three-slot COPY queues with HALF PIZ")
    mode.add_argument("--compare-copy", action="store_true",
                        help="Compare direct and dedicated HALF readback with PIZ")
    parser.add_argument("--queue-workers", type=int, choices=(1,2), default=1,
                        help="Parallel writers for both queue comparison paths")
    args = parser.parse_args()
    if args.compare_pipeline:
        args.compare_copy = True
    args.output = args.output.resolve()
    args.output.mkdir(parents=True, exist_ok=False)
    plans = [(False, "zip", 3)] + [(True, c, 3) for c in dict.fromkeys(args.codecs)]
    if "piz" in args.codecs:
        plans.append((True, "piz", 1))
    jobs = []
    for i in range(args.rounds):
        if args.compare_present:
            reference = args.output / f"r{i}-present"
            for skip in ((True, False) if i%2 else (False, True)):
                folder = args.output / f"r{i}-offline" if skip else reference
                run(args, folder, True, "piz", args.queue_workers, dedicated=True,
                    pipeline=True, no_present=skip)
                jobs.append((folder, reference))
            continue
        if args.compare_writers:
            reference = args.output / f"r{i}-w1"
            for workers in ((2,1) if i%2 else (1,2)):
                folder = args.output / f"r{i}-w{workers}"
                run(args, folder, True, "piz", workers, dedicated=True, pipeline=True)
                jobs.append((folder, reference))
            continue
        if args.compare_copy:
            reference = args.output / (f"r{i}-copy" if args.compare_pipeline else f"r{i}-direct")
            for dedicated in ((True,False) if i%2 else (False,True)):
                variant = "pipeline" if args.compare_pipeline else "copy"
                folder = args.output / f"r{i}-{variant}" if dedicated else reference
                run(args,folder,True,"piz",args.queue_workers,dedicated or args.compare_pipeline,
                    pipeline=dedicated and args.compare_pipeline)
                jobs.append((folder,reference))
            continue
        reference = args.output / f"r{i}-float-zip-3"
        for half, codec, workers in (plans if i%2 == 0 else reversed(plans)):
            folder = args.output / f"r{i}-{'half' if half else 'float'}-{codec}-{workers}"
            run(args, folder, half, codec, workers)
            jobs.append((folder, reference))
    # Decode only after the last timing measurement to avoid disk/CPU contention.
    summarize = queue_report if args.compare_copy or args.compare_present else report
    rows = [queue_report(*job, compare_writers=True) if args.compare_writers else summarize(*job) for job in jobs]
    with (args.output/"comparison.csv").open("w", encoding="utf-8-sig", newline="") as fp:
        writer = csv.DictWriter(fp, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    print(args.output/"comparison.csv")


if __name__ == "__main__":
    main()
