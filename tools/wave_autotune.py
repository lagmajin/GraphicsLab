"""Calibrate tiled DX12 queue scheduling using timing-only draws, once per workload."""
import argparse
import base64
import shutil
from concurrent.futures import ThreadPoolExecutor
import csv
import hashlib
import json
import math
import os
from pathlib import Path
import re
import statistics
import subprocess
import time
import uuid

EXE = Path("build/Release/shaderlab.exe")
MIB = 1024**2
PROBE_FRAMES = 20
WARMUP_MS = 700
MIN_GAIN = .03
TIE = .02


def candidates(width, height, spp, stride, budget, shadows, alignment=1):
    """Use the fewest balanced bands under each limit. No path overflow."""
    yield dict(mode="inline", fifo=False, rows=0, capacity=0, stride=0, scratch=0)
    for mode, size, copies in (("paths", stride, 1), ("shadows", 3, 2)):
        if mode == "shadows" and not shadows:
            continue
        row_bytes = 16*width*(1+copies*size*spp)
        seen = set()
        # Compare a small working set with a wider band when it fits.
        for limit in (budget, min(budget, 64*MIB)):
            fit = min(height, (limit-16)//row_bytes, 8388608//(width*spp))
            if fit < 1:
                continue
            # Keep proposal donor groups inside one tile when possible.
            if fit < height and fit >= alignment:
                fit -= fit % alignment
                bands = math.ceil(height/fit)
                rows = math.ceil(height/(bands*alignment))*alignment
            else:
                rows = math.ceil(height/math.ceil(height/fit))
            if rows in seen:
                continue
            seen.add(rows)
            for fifo in ([False, True] if mode == "paths" else [False]):
                yield dict(mode=mode, fifo=fifo, rows=rows, capacity=rows*width*spp,
                           stride=size, scratch=16+rows*row_bytes)


def defines(plan):
    if not plan["capacity"]:
        return b""
    names = ["WAVE_SHADOWS"] if plan["mode"] == "shadows" else ["WAVE_PATHS","WAVE_PACKED_PATHS"]
    if plan["fifo"]:
        names.append("WAVE_FIFO")
    names += [f"WAVE_{key.upper()} {plan[key]}" for key in ("capacity","stride","rows")]
    return ("\n"+"".join("#define "+n+"\n" for n in names)).encode()


def probe_flags(flags):
    ignored = ("--out=", "--sequence=", "--gpu-warmup-ms=", "--gpu-replay", "--gpu-timing")
    return [a for a in flags if not a.startswith(ignored)]


def compiler_signature():
    """Match findDxc() for local driver/compiler cache invalidation."""
    sdk=os.environ.get("VULKAN_SDK")
    paths=[Path(sdk)/"Bin/dxc.exe"] if sdk else []
    paths.append(Path("dxc.exe"))
    command=shutil.which("dxc.exe")
    if command:
        paths.append(Path(command))
    paths.extend(Path("C:/VulkanSDK").glob("*/Bin/dxc.exe"))
    for exe in paths:
        if exe.is_file():
            values=[]
            for p in (exe,exe.with_name("dxcompiler.dll"),exe.with_name("dxil.dll")):
                if p.is_file():
                    stat=p.stat()
                    values.append((str(p.resolve()),stat.st_size,stat.st_mtime_ns))
            return values
    return []


def program_files(plan):
    names=["vs.dxil","ps.dxil","pps.dxil"]
    if plan["capacity"]:
        names.extend(("ps.dxil.PSWaveTrace","ps.dxil.PSWaveResolve"))
    return names


def encode_program(work, plan):
    folder=work/"31_generic_path.hlsl.compiled"
    blobs={}
    for name in program_files(plan):
        binary=(folder/name).read_bytes()
        blobs[name]=[hashlib.sha256(binary).hexdigest(),base64.b64encode(binary).decode("ascii")]
    return blobs


def restore_program(work, plan, blobs):
    # Use a fixed file list derived from the recomputed plan. Verify every
    # local DXIL container before staging any of them for the renderer.
    validated={}
    try:
        for name in program_files(plan):
            checksum,encoded=blobs[name]
            binary=base64.b64decode(encoded,validate=True)
            if (len(binary)<32 or binary[:4]!=b"DXBC" or int.from_bytes(binary[24:28],"little")!=len(binary)
                    or hashlib.sha256(binary).hexdigest()!=checksum):
                return False
            validated[name]=binary
    except (ValueError,KeyError,TypeError):
        return False
    folder=work/"31_generic_path.hlsl.compiled"
    folder.mkdir()
    for name,binary in validated.items():
        (folder/name).write_bytes(binary)
    return True


def cache_key(job, header, flags):
    # Output names, random phase and clip duration do not change queue sizing.
    # Keep frame origin, lens, geometry, DXR, shading, sampling and guide planes.
    digest = hashlib.sha256()
    digest.update(header)
    inputs = [EXE, Path(__file__), Path("tools/render_sequence.ps1"),
              Path(job["work"])/"31_generic_path.hlsl", Path(job["work"])/"scene_generated.bin",
              Path("shaders/common.hlsl"), *sorted(Path("shaders/lib").rglob("*.hlsli"))]
    stable = []
    for flag in flags:
        if flag.startswith("--atlas="):
            inputs.append(Path(flag.split("=",1)[1]))
        elif not flag.startswith("--wave-seed="):
            stable.append(flag)
    for path in inputs:
        with path.open("rb") as f:
            for data in iter(lambda:f.read(1<<20),b""):
                digest.update(data)
        digest.update(b"\0")
    digest.update(json.dumps([stable,job["gpu"],job["budget"],compiler_signature()],sort_keys=True).encode())
    return digest.hexdigest()


def read_times(path, start):
    with path.open(newline="") as f:
        rows = list(csv.DictReader(f))
    if [int(row["frame"]) for row in rows] != list(range(start,start+PROBE_FRAMES)):
        raise ValueError("Missing GPU frame timestamps")
    times = []
    for row in rows:
        setup, main, total, trace, resolve = (float(row[k+"_ms"]) for k in
                                               ("setup","main","total","trace","resolve"))
        if (not all(math.isfinite(t) and t >= 0 for t in (setup, main, total, trace, resolve))
                or main <= 0 or not math.isclose(setup+main,total,rel_tol=2e-5)
                or trace+resolve > main*1.00002):
            raise ValueError("Invalid GPU timing")
        times.append(total)
    return times


def summarize(plan, times):
    # Skip two startup frames before tile variance and smoothing are available.
    stable = sorted(times[2:])
    return dict(plan=plan, times=times, median=statistics.median(stable),
                p90=stable[math.ceil(.9*len(stable))-1])


def select(trials):
    """Require repeatable wins against the faster of two baseline runs."""
    a,b = trials[0],trials[-1]
    if "error" in a or "error" in b:
        return 0,"missing baseline"
    base = min((a,b),key=lambda t:t["median"])
    if max(a["median"],b["median"]) > 1.10*base["median"]:
        return 0,"baseline drift"
    if any(t["p90"] > 1.35*t["median"] for t in (a,b)):
        return 0,"unstable baseline"
    eligible = []
    for i,t in enumerate(trials[1:-1],1):
        if "error" in t:
            continue
        ratios = [x/y for x,y in zip(t["times"][2:],base["times"][2:])]
        t["wins"] = sum(r<1 for r in ratios)
        t["gain"] = 1-t["median"]/base["median"]
        if t["p90"] > min(1.35*t["median"],1.03*base["p90"]):
            t["reject"] = "slow tail"
        elif t["gain"] < MIN_GAIN or t["wins"] < math.ceil(.70*len(ratios)):
            t["reject"] = "insufficient consistent gain"
        else:
            eligible.append(i)
    if not eligible:
        return 0,"no reliable improvement"
    fastest = min(trials[i]["median"] for i in eligible)
    finalists = [i for i in eligible if trials[i]["median"]<=fastest*(1+TIE)]
    return min(finalists,key=lambda i:(trials[i]["plan"]["scratch"],trials[i]["median"])), "measured gain"


def plan_args(plan):
    if not plan["capacity"]:
        return []
    return [f"--wave-{k}={plan[k]}" for k in ("capacity","rows","stride")]


def prepare(shader, flags, plan):
    before = time.perf_counter()
    try:
        subprocess.run([str(EXE),shader.as_posix(),*flags,*plan_args(plan),f"--sequence={PROBE_FRAMES}","--wave-prepare"],
                       timeout=150,check=True)
        error = None
    except (OSError,subprocess.SubprocessError) as exc:
        error = str(exc)
    return dict(ms=1000*(time.perf_counter()-before),error=error)


def measure(shader, flags, start, plan):
    work = shader.parent
    output = work/"probe_gpu.csv"
    args = flags+plan_args(plan)+["--wave-prepared","--gpu-probe","--gpu-timing",
                                 f"--gpu-warmup-ms={WARMUP_MS}",f"--sequence={PROBE_FRAMES}",
                                 f"--out={work.as_posix()}/probe"]
    before = time.perf_counter()
    try:
        output.unlink(missing_ok=True)
        subprocess.run([str(EXE),shader.as_posix(),*args],timeout=150,check=True)
        result = summarize(plan,read_times(output,start))
    except (OSError,ValueError,KeyError,subprocess.SubprocessError) as exc:
        result = dict(plan=plan,error=str(exc))
    finally:
        output.unlink(missing_ok=True)
    result["wallMs"] = 1000*(time.perf_counter()-before)
    print("Wave probe", plan["mode"], "fifo" if plan["fifo"] else "", plan["rows"],
          result.get("median",result.get("error")),flush=True)
    return result


def calibrate(work, job, flags, plans):
    shaders = []
    source = (work/"31_generic_path.hlsl").read_bytes()
    include = b'#include "scene_generated.hlsl"'
    if source.count(include)!=1:
        raise ValueError("Expected a single generated scene include")
    trials=[]
    try:
        for i,plan in enumerate(plans):
            shader=work/f"variant{i}.hlsl"
            with shader.open("xb") as f:
                shaders.append(shader)
                f.write(source.replace(include,include+defines(plan)))
        # Compilation is CPU-only and isolated per variant. GPU trials are
        # always serial, and the baseline bytecode is reused at both ends.
        with ThreadPoolExecutor(max_workers=min(4,os.cpu_count() or 1)) as pool:
            built=list(pool.map(prepare,shaders,[flags]*len(plans),plans))
        for i in [*range(len(plans)),0]:
            if built[i]["error"]:
                trials.append(dict(plan=plans[i],error=built[i]["error"]))
            else:
                trials.append(measure(shaders[i],flags,job["start"],plans[i]))
        idx,reason=select(trials)
        ready="error" not in trials[idx]
        if ready:
            # Only reuse the exact bytecode that produced the selected timing.
            # Nothing executable is loaded from the persistent profile cache.
            Path(str(shaders[idx])+".compiled").rename(work/"31_generic_path.hlsl.compiled")
        return trials,idx,reason,ready,built
    finally:
        for shader in shaders:
            bundle=Path(str(shader)+".compiled")
            if bundle.is_dir():
                for item in bundle.iterdir():
                    item.unlink()
                bundle.rmdir()
            shader.unlink(missing_ok=True)


def cached(path, key, plans):
    # Recompute the decision. Do not accept flags, filenames or shader source from a profile.
    try:
        if path.stat().st_size>32*MIB:
            return None
        data=json.loads(path.read_text(encoding="utf-8"))
        if data["key"] != key or data["plan"] not in plans or not isinstance(data.get("compilation"),list):
            return None
        if not math.isfinite(data["calibrationMs"]) or data["calibrationMs"]<0:
            return None
        measured=data["trials"]
        if [t["plan"] for t in measured] != plans+[plans[0]]:
            return None
        checked=[]
        for p,t in zip(plans+[plans[0]],measured):
            times=t["times"]
            if len(times)!=PROBE_FRAMES or not all(math.isfinite(x) and x>0 for x in times):
                return None
            checked.append(summarize(p,times))
        idx,reason=select(checked)
        if data["plan"] != checked[idx]["plan"] or data["reason"] != reason:
            return None
        for row,stored in zip(checked,measured):
            row["wallMs"]=float(stored.get("wallMs",0))
            if not math.isfinite(row["wallMs"]):
                return None
        data["trials"]=checked
        data["plan"]=checked[idx]["plan"]
        return data
    except (OSError,ValueError,KeyError,TypeError,IndexError,OverflowError):
        return None


def adapter_key():
    try:
        raw=subprocess.check_output([str(EXE),"--wave-device"],timeout=10)
        return raw.decode("ascii").strip()
    except (OSError,ValueError,subprocess.SubprocessError):
        print("GPU identity unknown. Skipping persistent wave cache.")
        return ""


def tune(job):
    clock=time.perf_counter()
    job["gpu"]=adapter_key()
    work=Path(job["work"])
    header=work/"scene_generated.hlsl"
    original=header.read_bytes()
    shadows=bool(re.search(rb"(?m)^#define (HAS_MESH_LIGHTS|SAMPLE_ENVIRONMENT)\b",original))
    alignment = 16 if "--wave-proposals" in job["flags"] else 1
    plans=list(candidates(job["width"],job["height"],job["samples"],job["stride"],
                          job["budget"],shadows,alignment))
    flags=probe_flags(job["flags"])
    key=cache_key(job,original,flags)
    file=Path(job["cache"])/(key+".json")
    result=cached(file,key,plans) if job["gpu"] and not job["refresh"] else None
    hit=result is not None
    prepared=False
    if result:
        prepared=restore_program(work,result["plan"],result.pop("program",{}))
    if not result:
        trials=[]
        idx,reason=0,"memory budget"
        built=[]
        if job.get("cacheOnly"):
            reason="cache miss"
        elif len(plans)>1:
            trials,idx,reason,prepared,built=calibrate(work,job,flags,plans)
        result=dict(key=key,compilation=built,trials=trials,plan=plans[idx],reason=reason,gpu=job["gpu"],
                    budget=job["budget"],probeFrames=PROBE_FRAMES,warmupMs=WARMUP_MS)
        result["calibrationMs"]=1000*(time.perf_counter()-clock)
        if job["gpu"] and trials and not any("error" in t for t in trials) and reason in (
                "measured gain","no reliable improvement"):
            tmp=file.with_suffix("."+uuid.uuid4().hex+".tmp")
            try:
                file.parent.mkdir(exist_ok=True,parents=True)
                profile=dict(result,program=encode_program(work,result["plan"]))
                tmp.write_text(json.dumps(profile,allow_nan=False),encoding="utf-8")
                os.replace(tmp,file)
            except OSError as exc:
                print("Calibration cache unavailable:",exc)
            finally:
                if tmp.exists():
                    tmp.unlink(missing_ok=True)
    result["prepared"]=prepared
    result["programHit"]=hit and prepared
    result["cacheHit"]=hit
    result["lookupAndProbeMs"]=1000*(time.perf_counter()-clock)
    Path(job["report"]).write_text(json.dumps(result,allow_nan=False,indent=2),encoding="utf-8")
    header.write_bytes(original+defines(result["plan"]))


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("job",type=Path)
    tune(json.loads(parser.parse_args().job.read_text(encoding="utf-8-sig")))
