"""Ensure auto scheduling reports compare matching proposal streams."""
import csv
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import wave_auto_summary as report


class SummaryTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.folder = Path(work.name)
        variant = self.folder / "auto-share"
        variant.mkdir()
        profile = dict(plan=dict(rows=8, capacity=64, scratch=1024, mode="paths", fifo=True),
                       budget=2048, reason="measured gain", cacheHit=True, programHit=True)
        meta = dict(waveAuto=True, waveScratchBytes=1024, waveSelectionMs=100, scene="test",
                    width=8, height=8, seed=3, samples=1, frames=4, gpuReplay=True, dxr=False)
        for name, data in [("wave_selection", profile), ("run", meta)]:
            (variant / (name + ".json")).write_text(json.dumps(data), encoding="utf-8")
        self.base = dict(folder="share", mode="inline", shared=True, gpu_ms=10, wall_ms=100,
                         block4_log_rms=1)
        self.trial = dict(self.base, folder="auto-share", mode="paths", gpu_ms=8, wall_ms=180,
                          p95_ms=9, batch_rows=8, fifo=True, scratch_bytes=1024,
                          share_mae=0, share_peak=0, paired_max=2, paired_mae=1)

    def measure(self):
        with (self.folder / "comparison.csv").open("w", newline="") as handle:
            writer = csv.DictWriter(handle, fieldnames=self.trial)
            writer.writeheader()
            writer.writerows([self.base, self.trial])
        return next(report.summarize(self.folder))

    def test_gpu_gain_is_separate_from_wall_loss_and_matched_error(self):
        result = self.measure()
        self.assertAlmostEqual(result["saved_pct"], 20)
        self.assertEqual(result["wall_saved_ms"], -80)
        self.assertEqual(result["queue"], "fifo")
        self.assertEqual(result["peak"], 0)

    def test_reject_wrong_stream(self):
        self.base["shared"] = self.trial["shared"] = False
        with self.assertRaisesRegex(ValueError, "proposal"):
            self.measure()

    def test_reject_stale_profile(self):
        self.trial["batch_rows"] = 4
        with self.assertRaisesRegex(ValueError, "queue"):
            self.measure()

    def test_duplicate_export(self):
        with self.assertRaisesRegex(ValueError, "unique"):
            report.export(self.folder, [Path("a/test"), Path("b/Test")])
