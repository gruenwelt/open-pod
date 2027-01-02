"""Run with python -m unittest discover -s Companion."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

import prepare


class PreparationTests(unittest.TestCase):
    def test_reference(self):
        for hz in [110, 220, 440]:
            signal = np.sin(np.arange(44100) * (2 * np.pi * hz / 44100))
            pitch = prepare.reference(np.stack((signal, signal)), 44100)
            self.assertEqual(len(pitch), 10)
            for value in pitch:
                self.assertAlmostEqual(value, hz, delta=hz * .02)
        self.assertEqual(prepare.reference(np.zeros((2, 44100)), 44100), [0] * 10)

    def test_index(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            out = root / "packs"
            out.mkdir()
            first = root / "first.mp3"
            other = root / "other.mp3"
            first.write_bytes(b"one")
            other.write_bytes(b"two")
            item = {"id": prepare.key(first.name + json.dumps(prepare.stamp(first))), "lookup": "shared"}
            (out / (prepare.key(first.name) + ".json")).write_text(json.dumps(item))
            prepare.catalog(root, [first], out)
            catalog = out / "catalog.json"
            self.assertEqual(json.loads(catalog.read_text()), {"shared": prepare.key(first.name)})
            with patch.object(prepare, "lookup", return_value="shared"):
                prepare.catalog(root, [first, other], out)
                self.assertEqual(json.loads(catalog.read_text()), {})
                first.write_bytes(b"updated")
                prepare.catalog(root, [first], out)
                self.assertEqual(json.loads(catalog.read_text()), {})

    def test_incremental(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            out = root / "packs"
            out.mkdir()
            wave = np.zeros((2, 4410))
            with patch.object(prepare, "separate", return_value=(wave, wave, 44100)) as split, \
                    patch.object(prepare, "encode", side_effect=lambda _, __, file: file.write_bytes(b"ok")), \
                    patch.object(prepare, "lookup", return_value="alias"):
                first = root / "first.mp3"
                first.write_bytes(b"one")
                self.assertTrue(prepare.prepare(first, first.name, out))
                split.assert_called_once_with(first, "cpu")
                self.assertFalse(prepare.prepare(first, first.name, out, "mps"))
                second = root / "new.mp3"
                second.write_bytes(b"more")
                self.assertTrue(prepare.prepare(second, second.name, out, "mps"))
                split.assert_called_with(second, "mps")
                first.write_bytes(b"updated")
                self.assertTrue(prepare.prepare(first, first.name, out))
                self.assertEqual(split.call_count, 3)
