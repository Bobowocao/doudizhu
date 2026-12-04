#!/usr/bin/env python3
"""Extract leak-free stratified train/val base card corner crops and hard negatives from real screenshots."""

from __future__ import annotations

import argparse
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any

import cv2
import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parent.parent.parent
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

from tools.vision_cnn.config import (
    BG_CLASS,
    BG_INDEX,
    CALIBRATED_H,
    CALIBRATED_W,
    CLASS_TO_IDX,
    CLASSES,
    DEFAULT_VFX_VAL_DIR,
    HAND_CTX_PAD,
    HAND_WIN_H,
    HAND_WIN_W,
    HAND_Y_OFFSET,
    IMAGE_ROOTS,
    IMG_SIZE,
    RANK_CLASSES,
    SCRATCH_DATA_DIR,
    TBL_CTX_PAD,
    TBL_WIN_H,
    TBL_WIN_W,
    TBL_Y_OFFSET,
)
from vision.known_layout import KnownLayoutRecognizer


def safe_crop_bgr(img: np.ndarray, x0: int, y0: int, w: int, h: int) -> np.ndarray:
    """Crop [y0:y0+h, x0:x0+w] with edge border replication when near image edges."""
    ih, iw = img.shape[:2]
    pad_l = max(0, -x0)
    pad_t = max(0, -y0)
    pad_r = max(0, (x0 + w) - iw)
    pad_b = max(0, (y0 + h) - ih)
    cx0 = max(0, x0)
    cy0 = max(0, y0)
    cx1 = min(iw, x0 + w)
    cy1 = min(ih, y0 + h)
    patch = img[cy0:cy1, cx0:cx1]
    if pad_l or pad_t or pad_r or pad_b:
        patch = cv2.copyMakeBorder(patch, pad_t, pad_b, pad_l, pad_r, borderType=cv2.BORDER_REPLICATE)
    assert patch.shape[0] == h and patch.shape[1] == w
    return patch


def anchor_window(box: list[int] | tuple[int, int, int, int], win_w: int, win_h: int, y_off: int) -> tuple[int, int]:
    gx, gy, gw, _gh = box
    cx = gx + gw * 0.5
    x0 = int(round(cx - win_w * 0.5))
    y0 = int(round(gy + y_off))
    return x0, y0


def collect_all_screenshot_metadata(rec: KnownLayoutRecognizer) -> list[dict[str, Any]]:
    records: list[dict[str, Any]] = []
    for root in IMAGE_ROOTS:
        if not root.exists():
            continue
        for p in sorted(root.glob("*.jpg")):
            img = cv2.imread(str(p))
            if img is None:
                continue
            if img.shape[1] != CALIBRATED_W or img.shape[0] != CALIBRATED_H:
                img = cv2.resize(img, (CALIBRATED_W, CALIBRATED_H), interpolation=cv2.INTER_LINEAR)
            rep = rec.recognize_compatible(img)
            pos_entries: list[dict[str, Any]] = []
            for g in rep["hand"]:
                r = g.get("rank")
                if r in CLASS_TO_IDX and (r in ("SJ", "BJ") or g.get("margin", 0.0) >= 0.12):
                    pos_entries.append({"rank": r, "domain": "hand", "box": list(g["box"])})
            for play in rep["table"].get("plays", []):
                if play.get("status") != "visible":
                    continue
                for g in play.get("glyphs", []):
                    r = g.get("rank")
                    if r in CLASS_TO_IDX:
                        pos_entries.append(
                            {"rank": r, "domain": "table", "seat": play.get("seat"), "box": list(g["box"])}
                        )
            rel = str(p.relative_to(PROJECT_ROOT)).replace("\\", "/")
            records.append(
                {
                    "path": str(p),
                    "rel_path": rel,
                    "ranks": Counter(e["rank"] for e in pos_entries),
                    "entries": pos_entries,
                    "table_plays": rep["table"].get("plays", []),
                }
            )
    return records


def stratified_image_split(records: list[dict[str, Any]], val_ratio: float = 0.24, seed: int = 20261204) -> tuple[list[int], list[int]]:
    """Split screenshot indices ensuring EVERY rank 0..14 has both train and val coverage, preferring natural holdouts in val."""
    rng = np.random.default_rng(seed)
    n = len(records)
    target_val = max(10, int(round(n * val_ratio)))

    # Give priority to real_holdout / real_regression frames while keeping rank balance,
    # and keep g1_07_0eff7626.jpg (unique table BJ) in train so table-scale BJ is seen.
    def is_preferred_val(rec: dict[str, Any]) -> bool:
        rp = rec["rel_path"]
        if "g1_07_0eff7626" in rp:
            return False
        return ("real_holdout" in rp) or ("real_regression" in rp)

    forced_train = {i for i, rec in enumerate(records) if "g1_07_0eff7626" in rec["rel_path"]}

    best_split: tuple[list[int], list[int]] | None = None
    best_score = -1e9

    for attempt in range(400):
        indices = [i for i in range(n) if i not in forced_train]
        rng.shuffle(indices)
        # Try biased selection of ~target_val images
        val_set: set[int] = set()
        pref = [i for i in indices if is_preferred_val(records[i])]
        other = [i for i in indices if not is_preferred_val(records[i])]
        ordered = pref + other
        # Deterministic variation across attempts
        if attempt > 0:
            rng.shuffle(ordered)
        for i in ordered:
            if len(val_set) >= target_val:
                break
            if any(records[i]["ranks"].values()):
                val_set.add(i)

        train_counts = Counter()
        val_counts = Counter()
        for idx, rec in enumerate(records):
            target = val_counts if idx in val_set else train_counts
            target.update(rec["ranks"])

        if any(train_counts[r] < 8 or val_counts[r] < 3 for r in RANK_CLASSES):
            continue

        # Score minimum class count in val + balance + holdout alignment
        min_val = min(val_counts[r] for r in RANK_CLASSES)
        min_train = min(train_counts[r] for r in RANK_CLASSES)
        pref_hits = sum(1 for i in val_set if is_preferred_val(records[i]))
        score = min_val * 20 + min_train * 5 + pref_hits * 2
        if score > best_score:
            best_score = score
            train_ids = sorted(i for i in range(n) if i not in val_set)
            val_ids = sorted(val_set)
            best_split = (train_ids, val_ids)

    if best_split is None:
        raise RuntimeError("无法在 52 张真机截图中找到全 15 类均满足 Train>=3 且 Val>=2 的零泄露划分！")
    return best_split


def extract_crops_for_indices(
    records: list[dict[str, Any]],
    indices: list[int],
    seed: int,
) -> tuple[dict[str, list[dict[str, Any]]], list[dict[str, Any]]]:
    """Return (pos_by_rank_domain_crops, hard_neg_crops) with BGR uint8 context patches."""
    rng = np.random.default_rng(seed)
    pos_crops: dict[str, list[dict[str, Any]]] = defaultdict(list)
    neg_crops: list[dict[str, Any]] = []

    for idx in indices:
        rec = records[idx]
        img = cv2.imread(rec["path"])
        if img.shape[1] != CALIBRATED_W or img.shape[0] != CALIBRATED_H:
            img = cv2.resize(img, (CALIBRATED_W, CALIBRATED_H), interpolation=cv2.INTER_LINEAR)

        # Positive card corners (hand + table)
        for ent in rec["entries"]:
            r = ent["rank"]
            domain = ent["domain"]
            if domain == "hand":
                win_w, win_h, y_off, pad = HAND_WIN_W, HAND_WIN_H, HAND_Y_OFFSET, HAND_CTX_PAD
            else:
                win_w, win_h, y_off, pad = TBL_WIN_W, TBL_WIN_H, TBL_Y_OFFSET, TBL_CTX_PAD
            x0, y0 = anchor_window(ent["box"], win_w, win_h, y_off)
            ctx = safe_crop_bgr(img, x0 - pad, y0 - pad, win_w + 2 * pad, win_h + 2 * pad)
            pos_crops[r].append(
                {
                    "domain": domain,
                    "ctx": ctx,
                    "win_w": win_w,
                    "win_h": win_h,
                    "pad": pad,
                    "rel_path": rec["rel_path"],
                }
            )

            # Hard negative 1: off-center half-cut card corners (prevents sliding-window edge FPs!)
            half_shifts = [-38, -28, 28, 38] if domain == "hand" else [-30, -21, 21, 30]
            for dx in rng.choice(half_shifts, size=2, replace=False):
                nctx = safe_crop_bgr(img, x0 + int(dx) - pad, y0 - pad, win_w + 2 * pad, win_h + 2 * pad)
                neg_crops.append({"kind": f"{domain}_offcenter", "ctx": nctx, "win_w": win_w, "win_h": win_h, "pad": pad})

            # Hard negative 2: card center / lower body area (suits/art/blank white, zero corner rank)
            dy_center = 125 if domain == "hand" else 92
            cctx = safe_crop_bgr(img, x0 + int(rng.integers(-8, 9)) - pad, y0 + dy_center - pad, win_w + 2 * pad, win_h + 2 * pad)
            neg_crops.append({"kind": f"{domain}_card_body", "ctx": cctx, "win_w": win_w, "win_h": win_h, "pad": pad})

        # Hard negative 3: pure table green felt + action bar button text + avatar/badge regions
        felt_rois = [
            (430, 260), (760, 260), (1120, 260), (1460, 260), (1820, 260),
            (500, 410), (960, 410), (1450, 410), (1880, 410),
        ]
        for fx, fy in felt_rois:
            # Verify no overlap with any detected table play box
            overlaps = any(
                not (fx + TBL_WIN_W < pb[0] - 10 or fx > pb[0] + pb[2] + 10 or fy + TBL_WIN_H < pb[1] - 10 or fy > pb[1] + pb[3] + 10)
                for play in rec["table_plays"]
                for pb in [play.get("box")]
                if pb is not None
            )
            if not overlaps:
                fctx = safe_crop_bgr(img, fx - TBL_CTX_PAD, fy - TBL_CTX_PAD, TBL_WIN_W + 2 * TBL_CTX_PAD, TBL_WIN_H + 2 * TBL_CTX_PAD)
                neg_crops.append({"kind": "felt_clean", "ctx": fctx, "win_w": TBL_WIN_W, "win_h": TBL_WIN_H, "pad": TBL_CTX_PAD})

        # Action buttons / HUD badge edges / red-envelope / avatar / bottom margin text crops
        hud_boxes = [
            (640, 505, TBL_WIN_W, TBL_WIN_H, TBL_CTX_PAD),   # 不出 button
            (820, 505, TBL_WIN_W, TBL_WIN_H, TBL_CTX_PAD),   # button border
            (1210, 505, TBL_WIN_W, TBL_WIN_H, TBL_CTX_PAD),  # 提示 button
            (1340, 505, TBL_WIN_W, TBL_WIN_H, TBL_CTX_PAD),  # button text
            (1640, 505, TBL_WIN_W, TBL_WIN_H, TBL_CTX_PAD),  # 出牌 button
            (1960, 355, TBL_WIN_W, TBL_WIN_H, TBL_CTX_PAD),  # right avatar/red env/badge
            (250, 355, TBL_WIN_W, TBL_WIN_H, TBL_CTX_PAD),   # left avatar/badge
            (1160, 40, TBL_WIN_W, TBL_WIN_H, TBL_CTX_PAD),   # top kitty cards / header
            (1260, 40, TBL_WIN_W, TBL_WIN_H, TBL_CTX_PAD),
            (60, 720, HAND_WIN_W, HAND_WIN_H, HAND_CTX_PAD), # left margin next to hand
            (2360, 720, HAND_WIN_W, HAND_WIN_H, HAND_CTX_PAD), # right margin
        ]
        for bx, by, ww, wh, pad in hud_boxes:
            hctx = safe_crop_bgr(img, bx - pad, by - pad, ww + 2 * pad, wh + 2 * pad)
            neg_crops.append({"kind": "hud_text_edge", "ctx": hctx, "win_w": ww, "win_h": wh, "pad": pad})

    return dict(pos_crops), neg_crops


def main() -> None:
    parser = argparse.ArgumentParser(description="Extract base crops for anti-VFX CNN training & read-only val")
    parser.add_argument("--out-dir", type=Path, default=SCRATCH_DATA_DIR)
    parser.add_argument("--vfx-val-dir", type=Path, default=DEFAULT_VFX_VAL_DIR)
    parser.add_argument("--seed", type=int, default=20261204)
    args = parser.parse_args()

    vfx_samples = list(args.vfx_val_dir.glob("*")) if args.vfx_val_dir.exists() else []
    print(f"[INFO] vfx_samples dir exists={args.vfx_val_dir.exists()}, count={len(vfx_samples)}")

    rec = KnownLayoutRecognizer()
    records = collect_all_screenshot_metadata(rec)
    print(f"[INFO] Scanned {len(records)} real 2556x1179 screenshots.")

    train_ids, val_ids = stratified_image_split(records, val_ratio=0.24, seed=args.seed)
    train_pos, train_neg = extract_crops_for_indices(records, train_ids, seed=args.seed + 1)
    val_pos, val_neg = extract_crops_for_indices(records, val_ids, seed=args.seed + 2)

    train_counts = {r: len(train_pos.get(r, [])) for r in RANK_CLASSES}
    val_counts = {r: len(val_pos.get(r, [])) for r in RANK_CLASSES}
    print(f"[SPLIT] Train images={len(train_ids)}, Val images={len(val_ids)}")
    print(f"[TRAIN POS] total={sum(train_counts.values())} per_rank={train_counts}")
    print(f"[VAL POS]   total={sum(val_counts.values())} per_rank={val_counts}")
    print(f"[HARD NEG]  train_pool={len(train_neg)}, val_pool={len(val_neg)}")

    assert all(train_counts[r] >= 8 for r in RANK_CLASSES), f"Train rank deficit: {train_counts}"
    assert all(val_counts[r] >= 3 for r in RANK_CLASSES), f"Val rank deficit: {val_counts}"

    # Verify zero file overlap
    train_files = {records[i]["rel_path"] for i in train_ids}
    val_files = {records[i]["rel_path"] for i in val_ids}
    assert train_files.isdisjoint(val_files), "Data leakage between train and val!"

    args.out_dir.mkdir(parents=True, exist_ok=True)
    # Save compact numpy archives in scratch dir (never committed to git)
    import pickle
    with (args.out_dir / "base_pools.pkl").open("wb") as f:
        pickle.dump(
            {
                "train_files": sorted(train_files),
                "val_files": sorted(val_files),
                "train_pos": train_pos,
                "train_neg": train_neg,
                "val_pos": val_pos,
                "val_neg": val_neg,
            },
            f,
            protocol=pickle.HIGHEST_PROTOCOL,
        )
    meta = {
        "total_images": len(records),
        "train_images": len(train_ids),
        "val_images": len(val_ids),
        "train_pos_counts": train_counts,
        "val_pos_counts": val_counts,
        "train_neg_pool": len(train_neg),
        "val_neg_pool": len(val_neg),
        "vfx_val_samples_count": len(vfx_samples),
        "img_size": IMG_SIZE,
        "classes": list(CLASSES),
    }
    (args.out_dir / "base_meta.json").write_text(json.dumps(meta, indent=2, ensure_ascii=False), encoding="utf-8")
    print(f"[OK] Saved base_pools.pkl & base_meta.json to {args.out_dir}")


if __name__ == "__main__":
    main()
