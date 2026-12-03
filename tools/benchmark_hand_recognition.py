"""Quantitative hand recognition benchmark against verified human multiset ground truth.

Strictly separates dataset roles (dev_repro_set vs validation_set vs independent_holdout_set)
and verifies SHA-256 integrity of both source images and human review ground truth before & after.
"""
from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from game_profiles.doudizhu import normalize_rank
from vision.image_io import read_image
from vision.known_layout import KnownLayoutRecognizer
from vision.recognizer import TemplateRecognizer

DEFAULT_REVIEW_JSON = ROOT / "output" / "hand_review_submission_20261106_01" / "review_result.json"
DEFAULT_VALIDATION_JSON = ROOT / "output" / "hand_review_validation_20261106_01" / "validation_report.json"
DEFAULT_MANIFEST_JSON = ROOT / "output" / "run_real_baseline_round2_final_20261105" / "image_manifest.json"


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _multiset_metrics(gt: list[str], pred: list[str]) -> tuple[int, int, int]:
    cg, cp = Counter(gt), Counter(pred)
    tp = sum((cg & cp).values())
    fp = sum((cp - cg).values())
    fn = sum((cg - cp).values())
    return tp, fp, fn


def run_benchmark(
    review_json: Path = DEFAULT_REVIEW_JSON,
    validation_json: Path = DEFAULT_VALIDATION_JSON,
    manifest_json: Path = DEFAULT_MANIFEST_JSON,
) -> dict:
    hashes_before: dict[str, str] = {}
    for p in (review_json, validation_json, manifest_json):
        hashes_before[str(p)] = _sha256(p)

    validation = json.loads(validation_json.read_text(encoding="utf-8"))
    if validation.get("summary", {}).get("completion_status") != "complete":
        raise ValueError("人工真值校验未完成，不能运行冻结基准")

    manifest = json.loads(manifest_json.read_text(encoding="utf-8"))
    manifest_by_name = {row["filename"]: row for row in manifest["images"]}

    known_layout = KnownLayoutRecognizer()
    legacy = TemplateRecognizer()

    per_image = []
    totals = {
        "known_layout": {"tp": 0, "fp": 0, "fn": 0, "gt": 0, "pred": 0, "exact_multiset": 0, "count_exact": 0},
        "legacy_template": {"tp": 0, "fp": 0, "fn": 0, "gt": 0, "pred": 0, "exact_multiset": 0, "count_exact": 0},
    }
    error_breakdown: dict[str, Counter[str]] = {"fn_by_rank": Counter(), "fp_by_rank": Counter()}

    games = set()
    holdings = set()

    for val_item in validation["items"]:
        if not val_item.get("confirmation_valid"):
            continue
        fname = val_item["filename"]
        m_entry = manifest_by_name[fname]
        img_path = ROOT / "dataset" / "raw" / fname
        img_sha = _sha256(img_path)
        if img_sha != m_entry["sha256"]:
            raise ValueError(f"原图哈希不匹配: {fname}")
        hashes_before[str(img_path)] = img_sha

        games.add(m_entry.get("game_id"))
        holdings.add(m_entry.get("holding_id"))

        gt_ranks = [normalize_rank(r) for r in val_item["confirmed_ranks"]]
        img = read_image(img_path)

        # 1. KnownLayoutRecognizer (same-aspect compatible adapter)
        kl_res = known_layout.recognize_compatible(img)
        kl_raw_ranks = [g["rank"] for g in kl_res["hand"]]
        kl_pred = [normalize_rank(r) for r in kl_raw_ranks if r is not None]
        kl_unrecognized = sum(1 for r in kl_raw_ranks if r is None)
        tp, fp, fn = _multiset_metrics(gt_ranks, kl_pred)
        cg, cp = Counter(gt_ranks), Counter(kl_pred)
        error_breakdown["fn_by_rank"].update(cg - cp)
        error_breakdown["fp_by_rank"].update(cp - cg)

        totals["known_layout"]["tp"] += tp
        totals["known_layout"]["fp"] += fp
        totals["known_layout"]["fn"] += fn
        totals["known_layout"]["gt"] += len(gt_ranks)
        totals["known_layout"]["pred"] += len(kl_pred)
        totals["known_layout"]["exact_multiset"] += int(cg == cp)
        totals["known_layout"]["count_exact"] += int(len(kl_raw_ranks) == len(gt_ranks))

        # 2. Legacy TemplateRecognizer (historical baseline comparison)
        leg_dets = legacy.recognize(str(img_path))
        leg_pred = [normalize_rank(d.rank) for d in leg_dets]
        ltp, lfp, lfn = _multiset_metrics(gt_ranks, leg_pred)
        totals["legacy_template"]["tp"] += ltp
        totals["legacy_template"]["fp"] += lfp
        totals["legacy_template"]["fn"] += lfn
        totals["legacy_template"]["gt"] += len(gt_ranks)
        totals["legacy_template"]["pred"] += len(leg_pred)
        totals["legacy_template"]["exact_multiset"] += int(Counter(gt_ranks) == Counter(leg_pred))
        totals["legacy_template"]["count_exact"] += int(len(leg_pred) == len(gt_ranks))

        per_image.append({
            "filename": fname,
            "sha256": img_sha,
            "resolution": [int(img.shape[1]), int(img.shape[0])],
            "game_id": m_entry.get("game_id"),
            "holding_id": m_entry.get("holding_id"),
            "gt_count": len(gt_ranks),
            "gt_ranks": gt_ranks,
            "known_layout": {
                "candidate_count": len(kl_raw_ranks),
                "recognized_ranks": kl_pred,
                "unrecognized_count": kl_unrecognized,
                "tp": tp, "fp": fp, "fn": fn,
                "exact_multiset": (cg == cp),
                "count_exact": (len(kl_raw_ranks) == len(gt_ranks)),
                "table_status": kl_res["table"]["status"],
            },
            "legacy_template": {
                "detected_count": len(leg_pred),
                "tp": ltp, "fp": lfp, "fn": lfn,
            },
        })

    integrity_mismatches = [
        p for p, old_h in hashes_before.items() if _sha256(Path(p)) != old_h
    ]

    def finalize(m: dict, n_images: int) -> dict:
        tp, fp, fn, gt, pred = m["tp"], m["fp"], m["fn"], m["gt"], m["pred"]
        precision = tp / pred if pred else 0.0
        recall = tp / gt if gt else 0.0
        f1 = (2 * precision * recall / (precision + recall)) if (precision + recall) else 0.0
        return {
            **m,
            "precision": round(precision, 6),
            "recall": round(recall, 6),
            "f1": round(f1, 6),
            "miss_rate": round(fn / gt if gt else 0.0, 6),
            "false_positive_rate": round(fp / pred if pred else 0.0, 6),
            "exact_multiset_rate": round(m["exact_multiset"] / n_images if n_images else 0.0, 6),
            "candidate_count_accuracy": round(m["count_exact"] / n_images if n_images else 0.0, 6),
        }

    n_imgs = len(per_image)
    return {
        "schema": "hand-recognition-benchmark-v1",
        "dataset_partition": {
            "dev_repro_set": {"images": n_imgs, "games": sorted(g for g in games if g), "holdings": sorted(h for h in holdings if h)},
            "validation_set": {"images": 0, "status": "pending_new_game_samples"},
            "independent_holdout_set": {"images": 0, "status": "pending_unseen_game_samples"},
        },
        "scope_limitation": (
            "本基准基于已校验的 10 张开发复现集手牌人工多重集真值，反映开发样本表现；"
            "因缺少未参与开发的独立留出集，不冒充泛化正式准确率。"
        ),
        "integrity_verified": (len(integrity_mismatches) == 0),
        "integrity_mismatches": integrity_mismatches,
        "summary": {
            "known_layout": finalize(totals["known_layout"], n_imgs),
            "legacy_template": finalize(totals["legacy_template"], n_imgs),
        },
        "error_breakdown": {
            "fn_by_rank": dict(error_breakdown["fn_by_rank"]),
            "fp_by_rank": dict(error_breakdown["fp_by_rank"]),
        },
        "per_image": per_image,
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    report = run_benchmark()
    text = json.dumps(report, ensure_ascii=False, indent=2) + "\n"
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(text, encoding="utf-8")
    print(json.dumps({
        "integrity_verified": report["integrity_verified"],
        "known_layout": report["summary"]["known_layout"],
        "legacy_template": report["summary"]["legacy_template"],
        "error_breakdown": report["error_breakdown"],
    }, ensure_ascii=False))
    return 0 if report["integrity_verified"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
