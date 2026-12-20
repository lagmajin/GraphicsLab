"""Compare CUDA spatial + CPU history against resident CUDA history on matched EXRs."""
import argparse
import json
import time
from contextlib import ExitStack
from compare_sequences import np, read, sequence, Path
from hdr_sequence import SpatialFilter, temporal


def compare(root, count):
    files = [sequence(root/key) for key in ('raw','albedo','normal','primary_motion')]
    indices = sorted(files[0])[:count]
    if count < 2 or len(indices) != count or any(d.keys() != files[0].keys() for d in files):
        raise ValueError("Need complete matched guided primary sequence")
    modes = ['cpu_history', 'cuda_float', 'cuda_half']
    times = {mode: [] for mode in modes}
    error = {mode: [] for mode in modes[1:]}
    previous = last = None
    report = dict(frames=count, units='ms per frame excluding file IO, bytes per sequence')
    with ExitStack() as contexts:
        engines = {k:contexts.enter_context(SpatialFilter('cuda')) for k in modes}
        for k in modes[1:]:
            engines[k].start_primary(k=='cuda_half')
        for i in indices:
            x,a,n,m = [read(d[i]) for d in files]
            report['resolution'] = list(x.shape[1::-1])
            for k in modes:
                engine = engines[k]
                start = time.perf_counter()
                if k == 'cpu_history':
                    c = engine.filter_frame(x, (a,n))
                    history = c if previous is None else temporal(
                        c,previous,history,path=m,previous_path=last,primary=True)
                    previous,last = c,m
                else:
                    out = engine.resolve_primary(x,(a,n),m)
                times[k].append((time.perf_counter()-start)*1000)
                if k != 'cpu_history':
                    diff = np.abs(out-history)
                    error[k].append((diff.mean(dtype=np.float64),float(diff.max())))
        for k,f in engines.items():
            report[k] = dict(median_ms=float(np.median(times[k][1:])),first_ms=times[k][0],
                             upload=f.uploaded,download=f.downloaded)
            if k in error:
                report[k].update(mae=float(np.mean(error[k],axis=0)[0]),max_abs=max(v[1] for v in error[k]))
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root',type=Path)
    parser.add_argument('--frames',type=int,default=12)
    args = parser.parse_args()
    print(json.dumps(compare(args.root,args.frames),indent=2,allow_nan=False))
