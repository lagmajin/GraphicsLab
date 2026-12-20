import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from compare_specular_aa import validate


class MatchedRuns(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        for mode in ("off", "on", "reference"):
            path = self.root / mode
            path.mkdir()
            scene = {} if mode == "on" else {"specularAA": False}
            (path / "scene.json").write_text(json.dumps(scene))
            ref = mode == "reference"
            run = dict(seed=91 if ref else 17, samples=64 if ref else 4,
                       inputs=[mode, "shared"], backend="DX12", integrator="mis",
                       width=32, height=18, fps=24, frames=2, start=0, linear=True)
            (path / "run.json").write_text(json.dumps(run))

    def test_default_on(self):
        self.assertEqual(validate(self.root)["on"]["samples"], 4)

    def test_reject_unmatched_runs(self):
        for mode, change in (("on", dict(seed=12)), ("reference", dict(seed=17)),
                             ("reference", dict(samples=4)), ("off", dict(start=1)),
                             ("on", dict(inputs=["on", "changed"]))):
            with self.subTest(mode=mode, change=change):
                path = self.root / mode / "run.json"
                original = path.read_text()
                path.write_text(json.dumps({**json.loads(original), **change}))
                with self.assertRaises(ValueError):
                    validate(self.root)
                path.write_text(original)
