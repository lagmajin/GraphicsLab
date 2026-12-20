"""Replay the same glass layers on CPU and CUDA. Exclude EXR I/O and spatial OIDN."""
import argparse
import json
import time
from pathlib import Path

from compare_sequences import cv, np, read, sequence
from hdr_sequence import SpatialFilter, FieldHistory, DielectricHistory


def compare(root):
    files = sequence(root/'raw')
    names = ['transmission', 'reflection', 'combined']
    diffs = {name: [] for name in names}
    cpu, cuda = DielectricHistory(), DielectricHistory()
    times = [[], []]
    transfer = [0,0]
    with SpatialFilter("cuda") as engine:
        engine.start_primary(False)
        gpu = FieldHistory(engine, required=True)
        for i in sorted(files):
            def layer(name):
                return read(root/name/files[i].name)
            def scalar(name):
                return cv.imread(str(root/name/files[i].name), cv.IMREAD_UNCHANGED)
            rgb = layer('raw')
            aux = (layer('albedo'), layer('normal')) if (root/'albedo').is_dir() else None
            current = engine.filter_frame(rgb,aux)
            args = (rgb,layer('reflection_raw'),current,scalar('normal_variance') if
                    (root/'normal_variance').is_dir() else None,layer('transmission_motion'),
                    layer('reflection_motion'),scalar('glass_id'))
            up,down = engine.uploaded,engine.downloaded
            for j,history in enumerate((cpu,cuda)):
                start = time.perf_counter()
                history.update(*args,gpu=gpu if j else None)
                times[j].append((time.perf_counter()-start)*1000)
            transfer[0] += engine.uploaded-up
            transfer[1] += engine.downloaded-down
            for j,name in enumerate(names):
                def get(h):
                    return h.filtered[j] if j<2 else h.filtered[0]+h.filtered[1]
                diff = np.abs(get(cpu)-get(cuda))
                diffs[name].append([diff.mean(dtype=np.float64),float(diff.max())])
    return dict(frames=len(files),resolution=list(rgb.shape[1::-1]),
                median_ms_cpu_cuda=[float(np.median(x[1:])) for x in times],
                history_upload_download_bytes=transfer,
                errors={k:dict(mae=float(np.mean(v,axis=0)[0]),max_abs=max(row[1] for row in v))
                        for k,v in diffs.items()})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root",type=Path)
    print(json.dumps(compare(parser.parse_args().root),indent=2,allow_nan=False))
