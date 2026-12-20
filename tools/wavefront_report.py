"""Offline, self-contained comparison of benchmark_wavefront captures."""
import argparse
import base64
import csv
import json
from pathlib import Path

import numpy as np

from check_product_sampling import load, read
from hdr_sequence import cv, preview


def encode(bgr):
    h,w=bgr.shape[:2]
    if w>720:
        bgr=cv.resize(bgr,(720,max(1,round(h*720/w))),interpolation=cv.INTER_AREA)
    ok, data=cv.imencode(".png",bgr,[cv.IMWRITE_PNG_COMPRESSION,6])
    if not ok:
        raise ValueError("PNG preview encoding failed")
    return "data:image/png;base64,"+base64.b64encode(data).decode("ascii")


def captures(folder):
    meta, frames=load(folder)
    camera=json.loads((folder/"scene.json").read_text(encoding="utf-8-sig"))["camera"]
    still=encode(preview(read(frames[0]),camera))
    mean=m2=0.
    for i,path in enumerate(frames,1):
        x=np.log1p(np.maximum(0,read(path)))
        delta=x-mean
        mean=mean+delta/i
        m2=m2+delta*(x-mean)
    rms=np.sqrt(np.maximum(0,m2.mean(axis=2))/(i-1))
    return meta,still,rms


def panel(folder):
    with (folder/"comparison.csv").open(encoding="utf-8-sig") as f:
        rows=list(csv.DictReader(f))
    if not rows or rows[0]["folder"]!="inline":
        raise ValueError("The first row must be the inline baseline")
    info=None
    for row in rows:
        path=folder/row["folder"]
        meta,still,rms=captures(path)
        if meta.get("waveAuto"):
            selection=json.loads((path/"wave_selection.json").read_text(encoding="utf8"))
            row["probes"]=[dict(plan=t["plan"], median=t.get("median"), p90=t.get("p90"),
                                wins=t.get("wins"), reject=t.get("reject"), failed="error" in t)
                           for t in selection["trials"]]
        if info is None:
            info={k:meta[k] for k in ("scene","width","height","samples","frames","seed","gpuWarmupMs","dxr","productTile")}
            info["replay"]=meta.get("gpuReplay",False)
            info["candidates"]=meta["productCandidates"]
            ref=folder.parent/"reference"/"run.json"
            if row.get("reference_rmse") and ref.is_file():
                info["reference"]=json.loads(ref.read_text(encoding="utf-8-sig"))["samples"]
            info["range"]=float(max(.001,np.percentile(rms,99)))
        heat=cv.applyColorMap(np.rint(np.minimum(1,rms/info["range"])*255).astype(np.uint8),cv.COLORMAP_INFERNO)
        row.update(still=still,heat=encode(heat))
    return dict(info=info,rows=rows)


def report(root,output):
    trials=json.loads((root/"trials.json").read_text(encoding="utf-8-sig"))
    data=[panel(root/item["scene"]/("round-"+str(item["round"]))) for item in trials]
    template=Path(__file__).with_suffix(".html").read_text(encoding="utf-8-sig")
    # Do not let scene names terminate a script block.
    payload=json.dumps(data,allow_nan=False).replace("<",r"\u003c")
    output.write_text(template.replace("__TRIAL_DATA__",payload),encoding="utf-8")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root",type=Path)
    parser.add_argument("--out",type=Path)
    args=parser.parse_args()
    report(args.root,args.out or args.root/"comparison.html")
