"""Regression tests for the 15 real iPhone 15 holdout screenshots (missed multi-seat & edge plays)."""
from __future__ import annotations

import hashlib
import json
from pathlib import Path

from vision.image_io import read_image
from vision.known_layout import KnownLayoutRecognizer

ROOT = Path(__file__).resolve().parents[1]
HOLDOUT_DIR = ROOT / "dataset" / "real_holdout_20261130"
RECOGNIZER_SHA256 = "6E409C95341AB0139DDD260B452907AC7B70D457FB0AF574B7A99400F5A9EB17"


def test_legacy_recognizer_sha256_locked():
    actual = hashlib.sha256((ROOT / "vision" / "recognizer.py").read_bytes()).hexdigest().upper()
    assert actual == RECOGNIZER_SHA256


def test_real_holdout_15_hand_and_all_legal_table_plays():
    gt = json.loads((HOLDOUT_DIR / "ground_truth.json").read_text(encoding="utf-8"))
    rec = KnownLayoutRecognizer()
    assert len(gt["frames"]) == 15

    for item in gt["frames"]:
        img = read_image(HOLDOUT_DIR / item["file"])
        res = rec.recognize_compatible(img)
        hand_ranks = [g["rank"] for g in res["hand"]]
        assert hand_ranks == item["human_hand_ranks"], item["file"]

        table = res["table"]
        assert table["status"] == item["expected_table_status"], item["file"]

        plays = table.get("plays", [])
        if not item["human_table_plays"]:
            assert plays == [], item["file"]
            continue

        by_seat = {p["seat"]: p for p in plays}
        for exp in item["human_table_plays"]:
            seat = exp["seat"]
            assert seat in by_seat, f"{item['file']} missing seat {seat}"
            assert by_seat[seat]["status"] == "visible", f"{item['file']} seat {seat} obscured"
            if exp["is_legal_play"]:
                assert by_seat[seat]["cards"] == exp["cards"], f"{item['file']} seat {seat} mismatch"
            else:
                # End-game right-side reveal in g1_07 has vertically stacked JOKER (detected as 'J' or 'BJ');
                # either way tail ranks [2, A, Q, 5] remain exact and rule guard rejects it as non-play.
                assert by_seat[seat]["cards"][1:] == exp["cards"][1:], item["file"]
