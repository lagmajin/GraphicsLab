"""GPU branch history versus CPU oracle on identical float32 layers."""
import sys
import unittest
from pathlib import Path
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from hdr_sequence import FieldHistory, SpatialFilter, temporal


@unittest.skipUnless((ROOT/'build/temporal/temporal_cuda.dll').exists() and
                     (ROOT/'tools/oidn/bin/OpenImageDenoise.dll').exists(), "CUDA extension unavailable")
class FieldTests(unittest.TestCase):
    def setUp(self):
        self.engine = SpatialFilter("auto")
        self.addCleanup(self.engine.__exit__, None, None, None)
        self.engine.start_primary(False)
        self.shape = (39, 65, 3)
        self.base = np.random.default_rng(7).random(self.shape, dtype=np.float32)
        self.engine.apply(self.base)
        if self.engine.active != 'cuda':
            self.skipTest('No CUDA device')
        self.path = np.zeros_like(self.base)
        self.path[..., 2] = 1
        self.var = np.full(self.shape[:2], .02, np.float32)

    def test_device_flow_and_partition(self):
        import ctypes as ct
        from hdr_sequence import split_spatial, cv
        rng = np.random.default_rng(77)
        x = rng.random(self.shape,dtype=np.float32)
        second = np.roll(x, 2, axis=1)
        path = self.path.copy()
        path[:, :7, 2] = -1
        ids = np.ones(self.shape[:2],np.float32)
        r = x*rng.random(self.shape,dtype=np.float32)
        state = FieldHistory(self.engine, True)
        expected = split_spatial(x,r,self.engine.apply(x),path)
        combined, pair = state.glass_frame(x,r,None,(path,path),self.var,ids)
        for a,b in zip(expected,pair):
            np.testing.assert_allclose(a,b,atol=2e-6)
        np.testing.assert_array_equal(combined,pair[0]+pair[1])
        _, pair = state.glass_frame(second,np.roll(r,2,axis=1),None,(path,path),self.var,ids,False)
        self.assertIsNone(pair)
        # Read the same grid used by the history pass to verify both signs.
        e = self.engine
        def read_flow():
            out = np.empty((*self.shape[:2],4),np.float32)
            e.api.oidnReadBuffer(e.gpu["optical"],ct.c_size_t(0),ct.c_size_t(out.nbytes),
                                 ct.c_void_p(out.ctypes.data))
            e._check()
            return out
        def upload(key,data):
            e._upload(key,data)
            return e.api.oidnGetBufferData(e.gpu[key])
        status = e.kernel.glassStage(1,self.shape[1],self.shape[0],upload("branch0_rgb1",second),
            upload("branch0_rgb0",x),e.api.oidnGetBufferData(e.gpu["optical"]),
            e.api.oidnGetBufferData(e.gpu["pyramids"]),None,None,None)
        self.assertEqual(status,0)
        field=read_flow()[10:-10,12:-12]
        np.testing.assert_allclose(np.median(field,axis=(0,1)),[-2,0,2,0],atol=.4)

    def test_split(self):
        for variance in (None, self.var):
            state = FieldHistory(self.engine, True)
            previous = history = paths = glass = prior = None
            for frame in range(5):
                t, r = self.path.copy(), self.path.copy()
                t[...,0], r[...,0] = 1.25, -1.5
                t[:, 10:20, 2] = 0
                t[:, 20:30, 2] = -1
                r[:, 20:30, 2] = -1
                r[10:15, :, 2] = 0
                ids = np.ones(self.shape[:2], np.float32)
                ids[:,14:16] = 1+frame
                current = (self.base*.7+.01*frame, self.base*.3+.015*frame)
                v = None if variance is None else variance.copy()
                if frame==2 and v is not None:
                    v[:20] = .25
                result = state.update(current,previous,(t,r),v,ids)
                expected = current if frame==0 else (
                    temporal(current[0],previous[0],history[0],v,prior,t,paths[0],
                             glass=ids, previous_glass=glass),
                    temporal(current[1],previous[1],history[1],v,prior,r,paths[1],reflection_only=True))
                for a,b in zip(result,expected):
                    np.testing.assert_allclose(a,b,atol=3e-6,rtol=2e-5)
                np.testing.assert_array_equal(result[1][10:15], current[1][10:15])
                previous,history,paths,glass,prior = current,expected,(t,r),ids,v

    def test_variance_rejection(self):
        for primary in (True, False):
            path = self.path if primary else None
            state = FieldHistory(self.engine, True)
            state.update((self.base,),None,(path,),self.var,primary=primary)
            v = self.var.copy()
            v[:15] = .25
            x = self.base + .025
            y, = state.update((x,),(self.base,),(path,),v,primary=primary)
            ref = temporal(x,self.base,self.base,v,self.var,path,path,primary=primary)
            np.testing.assert_allclose(y,ref,atol=3e-6,rtol=2e-5)
            np.testing.assert_allclose(y[:15],x[:15],atol=1e-6)
            self.assertGreater(np.abs(y[18:]-x[18:]).mean(),.001)
