"""Benchmark KnownLayoutRecognizer against the 15 archived real iPhone 15 holdout frames."""
from __future__ import annotations

import json
import time
from pathlib import Path

from vision.image_io import read_image
from vision.known_layout import KnownLayoutRecognizer

ROOT = Path(__file__).resolve().parents[1]
HOLDOUT_DIR = ROOT / "dataset" / "real_holdout_20261130"


def run_benchmark() -> dict:
    gt = json.loads((HOLDOUT_DIR / "ground_truth.json").read_text(encoding="utf-8"))
    rec = KnownLayoutRecognizer()
    rows = []
    hand_ok_count = 0
    legal_play_expected = 0
    legal_play_matched = 0

    for item in gt["frames"]:
        img_path = HOLDOUT_DIR / item["file"]
        t0 = time.perf_counter()
        img = read_image(img_path)
        res = rec.recognize_compatible(img)
        elapsed_ms = (time.perf_counter() - t0) * 1000.0

        pred_hand = [g["rank"] for g in res["hand"]]
        hand_ok = pred_hand == item["human_hand_ranks"]
        hand_ok_count += int(hand_ok)

        tbl = res["table"]
        plays = tbl.get("plays", [])
        # Legacy single-play fallback when running on pre-fix code
        if not plays and tbl.get("status") == "visible" and tbl.get("cards"):
            box = tbl.get("box")
            seat = "right" if (box and box[0] + box[2] / 2.0 > img.shape[1] * 0.62) else (
                "left" if (box and box[0] + box[2] / 2.0 < img.shape[1] * 0.38) else "self"
            )
            plays = [{"seat": seat, "status": "visible", "cards": tbl["cards"], "box": box}]

        pred_by_seat = {p["seat"]: p for p in plays if p.get("status") == "visible"}
        frame_plays_ok = True
        for exp in item["human_table_plays"]:
            if not exp["is_legal_play"]:
                continue
            legal_play_expected += 1
            got = pred_by_seat.get(exp["seat"])
            if got and list(got["cards"]) == exp["cards"]:
                legal_play_matched += 1
            else:
                frame_plays_ok = False
        if not item["human_table_plays"]:
            frame_plays_ok = tbl.get("status") == "empty"

        rows.append({
            "file": item["file"],
            "original_name": item["original_name"],
            "elapsed_ms": round(elapsed_ms, 2),
            "hand_ok": hand_ok,
            "pred_hand_count": len(pred_hand),
            "table_status": tbl.get("status"),
            "pred_plays": [
                {"seat": p["seat"], "status": p.get("status"), "cards": p.get("cards")}
                for p in plays
            ],
            "legacy_table_cards": tbl.get("cards", []),
            "frame_plays_ok": frame_plays_ok,
        })

    return {
        "total_frames": len(rows),
        "hand_exact_frames": hand_ok_count,
        "legal_play_expected": legal_play_expected,
        "legal_play_matched": legal_play_matched,
        "rows": rows,
    }


def main() -> None:
    report = run_benchmark()
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
