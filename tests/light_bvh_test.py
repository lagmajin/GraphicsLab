import json
from pathlib import Path
import struct
import sys
import tempfile
import unittest

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from light_bvh import build


class LightTree(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.scene = Path(folder.name) / "scene.json"
        self.binary = self.scene.with_suffix(".bin")

    def test_mixed_preserves_tables_and_ids(self):
        lights = [{"type": "ambient"}] + [
            dict(type="point", position=[x, 0, 0], color=[1, 1, 1], intensity=2)
            for x in [4, -2, -2]]
        self.scene.write_text(json.dumps(dict(lights=lights)))
        triangles = np.zeros((2, 40), dtype="<f4")
        triangles[1, [4, 9, 38]] = [4, 2, .25]
        data = triangles.tobytes() + bytes(range(96))
        self.binary.write_bytes(struct.pack("<4sIII", b"SLM1", 1, 2, 2) + data)
        roots = build(self.scene, self.binary)
        raw = self.binary.read_bytes()
        self.assertEqual(raw[16:16+len(data)], data)
        self.assertEqual(struct.unpack_from("<I", raw, 12)[0], 8)

        def node(index):
            return struct.unpack_from("<8f4I", raw, 16+320+48*index)

        root = node(roots["POINT"])
        self.assertEqual((root[0], root[4], root[3]), (-2, 4, 6))
        self.assertEqual(sorted(node(i)[10] for i in range(2, 7) if node(i)[11] == 1), [1, 2, 3])
        mesh = node(roots["MESH"])
        self.assertEqual((mesh[3], mesh[10]), (1, 1))  # area * density, primitive ID

    def test_no_finite_light_keeps_binary(self):
        self.scene.write_text('{"lights":[]}')
        data = struct.pack("<4sIII", b"SLM1", 1, 0, 0)
        self.binary.write_bytes(data)
        with self.assertRaisesRegex(ValueError, "point lights"):
            build(self.scene, self.binary)
        self.assertEqual(self.binary.read_bytes(), data)

    def test_malformed_size(self):
        self.scene.write_text('{"lights":[]}')
        self.binary.write_bytes(struct.pack("<4sIII", b"SLM1", 1, 1, 0))
        with self.assertRaisesRegex(ValueError, "layout"):
            build(self.scene, self.binary)
