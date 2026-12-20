"""Compare matched DX12 linear sequences. Temporal metrics assume a static scene."""
import argparse
import csv
import json
from pathlib import Path

import numpy as np

from check_product_sampling import gpu_summary, load, read


def block_means(image, size=4):
    h, w, c = image.shape
    ny, nx = h // size, w // size
    if not nx or not ny:
        raise ValueError("The image is smaller than one block")
    return image[:ny*size, :nx*size].reshape(ny, size, nx, size, c).mean((1, 3))


def proposal_counts(images, candidates):
    """Eligible mesh and HDRI proposals, before cosine/visibility rejection."""
    totals = np.zeros(3, dtype=np.float64)
    for image in images:
        if not np.isfinite(image).all() or (image < 0).any() or (image != np.floor(image)).any():
            raise ValueError("Expected integer-valued nonnegative proposal counters")
        first, shared, fallback = image.transpose(2,0,1)
        if np.any(shared+fallback > first*(candidates-1)):
            raise ValueError("More proposal exchanges than available candidates")
        totals += image.sum(axis=(0,1), dtype=np.float64)
    first, shared, fallback = map(int, totals)
    total = first+shared+fallback
    return dict(requested=total, generated=first+fallback, shared=shared, fallback=fallback,
                generation_saved_pct=100*shared/max(total,1))


def queue_counts(images, capacity, samples, mode, batch_rows=0):
    totals = np.zeros(3, dtype=np.float64)
    for image in images:
        if not np.isfinite(image).all() or (image < 0).any() or (image != np.floor(image)).any():
            raise ValueError("Expected integer-valued nonnegative queue counters")
        frame = image.sum(axis=(0, 1), dtype=np.float64)
        limit = samples * (2 if mode == "shadows" else 1)
        if (image.sum(axis=2) > limit).any():
            raise ValueError("Per-path limit exceeded")
        rows = batch_rows or len(image)
        for top in range(0,len(image),rows):
            band=image[top:top+rows].sum(axis=(0,1),dtype=np.float64)
            if (band[:2] > capacity).any():
                raise ValueError("Per-queue limit exceeded")
            if band[2] and np.max(band[:2]) != capacity:
                raise ValueError("Overflow without a full queue")
        totals += frame
    return dict(zip(("left", "right", "inline_fallback"), map(int, totals)))


def compare_images(files, baseline, reference=None):
    # Welford updates keep memory independent of sequence length. Use linear
    # RGB for parity, and log(1+RGB) for correlation in the non-emissive field.
    if len(files) != len(baseline) or len(files) < 2:
        raise ValueError("Need at least two matched frames")
    err = peak = mean = variance = block_variance = log_variance = adjacent = 0.
    square_error = absolute_error = 0.
    above = 0
    peak_frame = peak_x = peak_y = 0
    center = log_center = 0.
    for i, (file, ref) in enumerate(zip(files, baseline), 1):
        x = read(file).astype(np.float64)
        b = x if file == ref else read(ref)
        if x.shape != b.shape:
            raise ValueError("Resolution mismatch")
        if reference is not None:
            if reference.shape != x.shape:
                raise ValueError("Reference resolution mismatch")
            error = x-reference
            square_error += np.mean(error**2)
            absolute_error += np.mean(np.abs(error))
        diff = np.abs(x-b)
        maximum = float(diff.max())
        if maximum > peak:
            peak = maximum
            peak_frame = i-1
            peak_y, peak_x, _ = map(int, np.unravel_index(diff.argmax(), diff.shape))
        above += int(np.count_nonzero(np.any(diff > .01, axis=2)))
        err += diff.mean()
        mean += x.mean()
        delta = x-center
        center = center+delta/i
        scale = (i-1)/i
        variance += scale*np.mean(delta**2)
        log_delta = np.log1p(np.maximum(0,x))-log_center
        log_center = log_center+log_delta/i
        block_variance += scale*np.mean(block_means(log_delta)**2)
        log_variance += scale*np.mean(log_delta**2)
        adjacent += scale*.5*(np.mean(log_delta[:,1:]*log_delta[:,:-1])+
                              np.mean(log_delta[1:]*log_delta[:-1]))
    result = dict(mean=mean/i, paired_mae=err/i, paired_max=peak,
                temporal_rms=np.sqrt(variance/(i-1)),
                block4_log_rms=np.sqrt(block_variance/(i-1)),
                neighbor_cov_normalized=adjacent/max(1e-30,log_variance))
    result.update(paired_above_001=above, peak_frame_offset=peak_frame, peak_x=peak_x, peak_y=peak_y)
    if reference is not None:
        result.update(reference_rmse=np.sqrt(square_error/i), reference_mae=absolute_error/i)
    return result


def timing(folder, meta):
    setup, main, total, p95 = gpu_summary(folder,meta)
    times = np.atleast_1d(np.genfromtxt(folder/"frame_gpu.csv", names=True, delimiter=","))
    result = dict(gpu_ms=total, p95_ms=p95, setup_ms=setup, main_ms=main)
    if meta.get("gpuReplay"):
        captured = np.atleast_1d(np.genfromtxt(folder/"frame_capture_gpu.csv",names=True,delimiter=","))
        if (not np.array_equal(times["frame"], captured["frame"])
                or not np.isfinite(captured["total_ms"]).all() or (captured["total_ms"]<=0).any()
                or not np.allclose(captured["setup_ms"]+captured["main_ms"],captured["total_ms"],rtol=2e-5)):
            raise ValueError("Capture timestamps do not match GPU replay")
        result.update(capture_ms=np.median(captured["total_ms"]),
                      capture_p95_ms=np.percentile(captured["total_ms"],95))
    if ("trace_ms" in times.dtype.names) != ("resolve_ms" in times.dtype.names):
        raise ValueError("Incomplete queue pass timestamps")
    if "trace_ms" in times.dtype.names:
        trace, resolve = times["trace_ms"], times["resolve_ms"]
        if (not np.isfinite(trace+resolve).all() or (trace<0).any() or (resolve<0).any()
                or (trace+resolve > times["main_ms"]*1.00002).any()):
            raise ValueError("Invalid queue pass timestamps")
        result.update(trace_ms=np.median(trace), resolve_ms=np.median(resolve))
    return result


def compare(baseline, trials, reference=None):
    ref, first = load(baseline)
    target=None
    if reference:
        high, frames=load(reference)
        if (len(frames)!=1 or high["samples"]<=ref["samples"] or high.get("waveQueueCounts")
                or high.get("waveProposalCounts")
                or any(ref.get(k)!=high.get(k) for k in ("start","width","height","fps","backend","dxr",
                       "integrator","lightingMode","bsdfMode","coatSampling","indirectClamp","secondaryRoughness"))
                or high.get("productCounts") or high["scene"]!=ref["scene"]
                or (reference/"scene.json").read_bytes()!=(baseline/"scene.json").read_bytes()):
            raise ValueError("Expected a single higher-spp frame of this static scene")
        target=read(frames[0]).astype(np.float64)
    if ref.get("waveQueueCounts") or ref.get("productCounts") or ref.get("waveProposalCounts"):
        raise ValueError("Use a radiance baseline")
    settings = ("scene","seed","start","samples","frames","width","height","fps","backend","dxr",
                "integrator","lightingMode","bsdfMode","coatSampling","productCandidates",
                "adaptiveProduct","productTile","gpuWarmupMs","gpuReplay","indirectClamp","secondaryRoughness")
    rows = []
    for folder in [baseline]+list(trials):
        meta, files = load(folder)
        if len(files)!=meta["frames"] or [p.name for p in files]!=[p.name for p in first]:
            raise ValueError(f"Frame mismatch in {folder}")
        if (folder/"scene.json").read_bytes() != (baseline/"scene.json").read_bytes():
            raise ValueError("Different scene inputs")
        for key in settings:
            default = False if key=="gpuReplay" else None
            if ref.get(key,default)!=meta.get(key,default):
                raise ValueError(f"Mismatched {key} in {folder}")
        mode = meta.get("wavefrontMode","inline")
        row = dict(folder=folder.name, mode=mode, fifo=meta.get("waveFifo",False), shared=meta.get("waveProposals",False),
                   scratch_bytes=meta.get("waveScratchBytes",0), batch_rows=meta.get("waveBatchRows",0))
        wall=folder/"wall_ms.txt"
        if wall.is_file():
            row["wall_ms"]=float(wall.read_text(encoding="ascii"))
        if meta.get("waveAuto"):
            report=json.loads((folder/"wave_selection.json").read_text(encoding="utf-8-sig"))
            selected=report["plan"]
            if (selected["mode"]!=mode or selected["fifo"]!=row["fifo"]
                    or selected["rows"]!=row["batch_rows"] or selected["capacity"]!=meta["waveCapacity"]
                    or selected["scratch"]!=row["scratch_bytes"] or selected["scratch"]>report["budget"]
                    or report["cacheHit"]!=meta["waveCacheHit"]):
                raise ValueError("Wave selection does not match the rendered configuration")
            row.update(auto=True, cache_hit=report["cacheHit"], program_hit=report.get("programHit",False),
                       selection_ms=meta["waveSelectionMs"],
                       selection_reason=report["reason"], budget_bytes=report["budget"])
        if meta.get("waveProposalCounts"):
            counts = proposal_counts(map(read, files),meta["productCandidates"])
            row.update({"proposals_"+k:v for k,v in counts.items()})
        elif meta.get("waveQueueCounts"):
            row.update(queue_counts(map(read,files),meta["waveCapacity"],meta["samples"],mode,row["batch_rows"]))
        else:
            if meta.get("productCounts"):
                raise ValueError("Use radiance or WaveQueueCounts captures")
            row.update(timing(folder,meta))
            row.update(compare_images(files,first,target))
            if row.get("auto") and row["shared"] and not ref.get("waveProposals"):
                # Compare against the same random distribution when available.
                peers=[p for p in trials if p.name=="share"]
                if peers:
                    peer,align=load(peers[0])
                    if peer.get("waveProposals") and peer["wavefrontMode"]=="inline":
                        errors=compare_images(files,align)
                        row.update(share_mae=errors["paired_mae"],share_peak=errors["paired_max"])
            row["time_saved_pct"] = 100*(1-row["gpu_ms"]/(rows[0] if rows else row)["gpu_ms"])
        rows.append(row)
    return rows


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline",type=Path)
    parser.add_argument("trials",type=Path,nargs="+")
    parser.add_argument("--csv",type=Path)
    parser.add_argument("--reference",type=Path,help="Higher-spp static scene")
    args=parser.parse_args()
    rows = compare(args.baseline,args.trials,args.reference)
    if args.csv:
        with args.csv.open("w", encoding="utf-8",newline="") as output:
            writer=csv.DictWriter(output,fieldnames=list(dict.fromkeys(k for r in rows for k in r)))
            writer.writeheader()
            writer.writerows(rows)
    print(json.dumps(rows, indent=2, allow_nan=False))
