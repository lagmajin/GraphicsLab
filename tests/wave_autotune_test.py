"""CPU tests for wave scheduling, timing stability and cache invalidation."""
import copy
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"tools"))
import wave_autotune as wave


def plans(limit=320):
    return list(wave.candidates(1920,1080,4,4,limit*wave.MIB,True))


def profile(plan,value):
    return wave.summarize(plan,[100.,.001]+[value]*(wave.PROBE_FRAMES-2))


class WaveTuningTests(unittest.TestCase):
    def test_balanced_bands_and_memory(self):
        full=plans()
        self.assertEqual(len(full),7)
        self.assertEqual(full[1]["rows"],540)
        self.assertEqual(full[1]["scratch"],282009616)
        self.assertEqual(full[2],dict(full[1],fifo=True))
        self.assertEqual(len(plans(0)),1)
        self.assertEqual(len(plans(1)),4)
        for width,height,spp in [(191,107,3),(3840,2160,8),(8192,4320,128),(1280,720,1)]:
            for budget in (0,1024,8*wave.MIB,64*wave.MIB,320*wave.MIB,1024*wave.MIB):
                for stride in (4,5,8):
                    for plan in wave.candidates(width,height,spp,stride,budget,True,16):
                        self.assertLessEqual(plan["scratch"],budget)
                        if plan["mode"]=="inline":
                            self.assertFalse(wave.defines(plan))
                            continue
                        n=plan["capacity"]
                        self.assertEqual(n,plan["rows"]*width*spp)
                        self.assertLessEqual(n,8388608)
                        size=6 if plan["mode"]=="shadows" else stride
                        self.assertEqual(plan["scratch"],16*(1+plan["rows"]*width+n*size))

    def test_no_shadow_sources(self):
        p=list(wave.candidates(384,216,4,4,100*wave.MIB,False))
        self.assertEqual([a["mode"] for a in p],["inline","paths","paths"])
        self.assertIn(b"WAVE_PACKED_PATHS",wave.defines(p[1]))
        self.assertIn(b"WAVE_FIFO",wave.defines(p[2]))
        self.assertNotIn(b"WAVE_FIFO",wave.defines(p[1]))

    def test_speed_threshold_ties_and_tail(self):
        p=plans()
        a,b=profile(p[0],1.),profile(p[0],1.02)
        self.assertEqual(wave.select([a,profile(p[1],.98),b])[0],0)
        self.assertEqual(wave.select([a,profile(p[1],.90),profile(p[3],.91),b])[0],2)
        self.assertEqual(wave.select([a,profile(p[1],.90),profile(p[3],.93),b])[0],1)
        tail=wave.summarize(p[1],[.8]*17+[2.]*3)
        self.assertEqual(wave.select([a,tail,b])[0],0)
        marginal=wave.summarize(p[1],[.8]*12+[1.01]*8)
        self.assertEqual(wave.select([a,marginal,b])[0],0)

    def test_noise_or_failure_falls_back(self):
        p=plans()
        a=profile(p[0],1.)
        fast=profile(p[1],.65)
        self.assertEqual(wave.select([a,fast,profile(p[0],1.11)])[1],"baseline drift")
        self.assertEqual(wave.select([a,fast,{"error":"timeout"}])[0],0)
        self.assertEqual(wave.select([a,{"error":"unsupported"},fast,a])[0],2)
        noisy=wave.summarize(p[0],[1.]*17+[2.]*3)
        self.assertEqual(wave.select([noisy,fast,a])[1],"unstable baseline")

    def test_cache_revalidates_choice(self):
        p=plans(32)
        runs=[profile(x,.75 if i==1 else 1.) for i,x in enumerate(p+[p[0]])]
        data=dict(key="test",plan=p[1],reason="measured gain",trials=runs,calibrationMs=100,compilation=[])
        with tempfile.TemporaryDirectory() as d:
            file=Path(d)/"plan.json"
            file.write_text(json.dumps(data))
            self.assertEqual(wave.cached(file,"test",p)["plan"],p[1])
            self.assertIsNone(wave.cached(file,"old",p))
            self.assertIsNone(wave.cached(file,"test",plans(1)))
            for bad in (dict(data,plan=p[0]),dict(data,calibrationMs=-1),dict(data,trials=[])):
                file.write_text(json.dumps(bad))
                self.assertIsNone(wave.cached(file,"test",p))
            invalid=copy.deepcopy(data)
            invalid["trials"][1]["times"][4]=float("nan")
            file.write_text(json.dumps(invalid))
            self.assertIsNone(wave.cached(file,"test",p))
            file.write_text("{")
            self.assertIsNone(wave.cached(file,"test",p))

    def test_workload_key(self):
        with tempfile.TemporaryDirectory() as d, patch.object(wave,"compiler_signature",return_value=[]):
            work=Path(d)
            exe=work/"test.exe"
            for name in ("31_generic_path.hlsl","scene_generated.bin","test.exe","atlas.bin"):
                (work/name).write_bytes(b"first")
            flags=["--wave-seed=17","--width=640","--atlas="+str(work/"atlas.bin")]
            job=dict(work=work,gpu="device driver",budget=32)
            with patch.object(wave,"EXE",exe):
                def key(args=flags,opts=job):
                    return wave.cache_key(opts,b"scene",wave.probe_flags(args))
                old=key()
                self.assertEqual(old,key(["--wave-seed=847","--out=a","--gpu-timing","--sequence=5",*flags[1:]]))
                self.assertNotEqual(old,key(opts=dict(job,budget=20)))
                self.assertNotEqual(old,key(opts=dict(job,gpu="other")))
                self.assertNotEqual(old,key(flags+["--dxr"]))
                self.assertNotEqual(old,key(flags+["--wave-proposals"]))
                for name in ("31_generic_path.hlsl","scene_generated.bin","test.exe","atlas.bin"):
                    (work/name).write_bytes(b"second")
                    self.assertNotEqual(old,key())
                    (work/name).write_bytes(b"first")

    def test_cache_only_miss_and_zero_memory_skip_the_gpu(self):
        with tempfile.TemporaryDirectory() as d, patch.object(wave,"calibrate") as probe, \
                patch.object(wave,"adapter_key",return_value="gpu"), patch.object(wave,"cache_key",return_value="a"):
            work=Path(d)
            header=work/"scene_generated.hlsl"
            source=b"#define HAS_MESH_LIGHTS\n"
            header.write_bytes(source)
            report=work/"decision.json"
            params=dict(work=str(work),report=str(report),cache=str(work/"cache"),width=191,height=107,
                        samples=4,start=17,stride=8,flags=[],refresh=False)
            for budget,only,reason in [(0,False,"memory budget"),(8*wave.MIB,True,"cache miss")]:
                wave.tune(dict(params,budget=budget,cacheOnly=only))
                result=json.loads(report.read_text())
                self.assertEqual(result["reason"],reason)
                self.assertFalse(result["prepared"])
                self.assertEqual(result["plan"]["mode"],"inline")
                self.assertEqual(header.read_bytes(),source)
                self.assertFalse((work/"cache").exists())
            probe.assert_not_called()

    def test_probe_csv_validation(self):
        with tempfile.TemporaryDirectory() as tmp:
            csv=Path(tmp)/"probe.csv"
            header="frame,setup_ms,main_ms,total_ms,trace_ms,resolve_ms\n"
            data=[f"{n},1,2,3,0.4,0.3\n" for n in range(7,7+wave.PROBE_FRAMES)]
            csv.write_text(header+"".join(data))
            self.assertEqual(wave.read_times(csv,7),[3]*wave.PROBE_FRAMES)
            for first in ("","8,1,2,3,0,0\n","7,1,2,nan,0,0\n","7,1,2,3,1,2\n","7,1,2,4,1,1\n"):
                csv.write_text(header+first+"".join(data[1:]))
                with self.assertRaises(ValueError):
                    wave.read_times(csv,7)

    def test_partial_program_is_never_staged(self):
        with tempfile.TemporaryDirectory() as d:
            src,dst=Path(d)/"src",Path(d)/"dst"
            folder=src/"31_generic_path.hlsl.compiled"
            folder.mkdir(parents=True)
            dst.mkdir()
            data=b"DXBC"+bytes(20)+(32).to_bytes(4,"little")+bytes(4)
            p=plans()[1]
            for name in wave.program_files(p):
                (folder/name).write_bytes(data)
            blobs=wave.encode_program(src,p)
            corrupt=copy.deepcopy(blobs)
            corrupt["ps.dxil.PSWaveResolve"][0]="broken"
            self.assertFalse(wave.restore_program(dst,p,corrupt))
            self.assertFalse(any(dst.iterdir()))
            self.assertTrue(wave.restore_program(dst,p,blobs))
            self.assertEqual((dst/folder.name/"ps.dxil").read_bytes(),data)
