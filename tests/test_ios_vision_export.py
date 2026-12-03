"""Verify bit-exact template export for iOS and Python vision consistency vectors."""
from __future__ import annotations

import hashlib
import json
from pathlib import Path

import numpy as np

from vision.image_io import read_image
from vision.known_layout import TEMPLATES, KnownLayoutRecognizer

ROOT = Path(__file__).resolve().parents[1]
IOS_RES_DIR = ROOT / "ios" / "DoudizhuCounter" / "Resources"
VISION_VECTORS = ROOT / "contracts" / "cross_language_v1" / "vision_vectors.json"


def test_ios_template_bin_matches_npz_bit_for_bit():
    bin_path = IOS_RES_DIR / "known_layout_v1.bin"
    meta_path = IOS_RES_DIR / "known_layout_v1_meta.json"
    assert bin_path.is_file() and meta_path.is_file()

    meta = json.loads(meta_path.read_text(encoding="utf-8"))
    raw_bin = bin_path.read_bytes()
    assert hashlib.sha256(raw_bin).hexdigest() == meta["bin_sha256"]
    assert hashlib.sha256(TEMPLATES.read_bytes()).hexdigest() == meta["npz_sha256"]

    restored = np.frombuffer(raw_bin, dtype="<f4").reshape((meta["rows"], meta["dim"]))
    with np.load(TEMPLATES, allow_pickle=False) as orig:
        assert meta["ranks"] == [str(r) for r in orig["ranks"].tolist()]
        assert np.array_equal(restored, orig["vectors"])


def test_python_matches_cross_language_vision_vectors():
    doc = json.loads(VISION_VECTORS.read_text(encoding="utf-8"))
    recognizer = KnownLayoutRecognizer()
    assert len(doc["cases"]) == 10
    for case in doc["cases"]:
        img = read_image(ROOT / case["image_relative_path"])
        res = recognizer.recognize_compatible(img)
        exp = case["python_expected"]
        assert [g["rank"] for g in res["hand"]] == exp["hand_ranks"], case["filename"]
        assert res["table"]["status"] == exp["table_status"], case["filename"]
        assert list(res["table"]["cards"]) == exp["table_cards"], case["filename"]
        assert list(res["table_guide"]) == exp["table_guide"], case["filename"]
        assert [g["rank"] for g in res["hand"]] == case["human_hand_ranks"], case["filename"]
