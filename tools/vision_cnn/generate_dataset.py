#!/usr/bin/env python3
"""Generate >= 60k synthetic VFX training samples and leak-free read-only validation splits."""

from __future__ import annotations

import argparse
import json
import pickle
import sys
import time
from pathlib import Path
from typing import Any

import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parent.parent.parent
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

from tools.vision_cnn.config import BG_INDEX, CLASS_TO_IDX, IMG_SIZE, RANK_CLASSES, SCRATCH_DATA_DIR
from tools.vision_cnn.vfx_augment import synthesize_negative_rgb, synthesize_positive_rgb


def _sample_pos_item(items: list[dict[str, Any]], rng: np.random.Generator) -> dict[str, Any]:
    hand_items = [x for x in items if x["domain"] == "hand"]
    tbl_items = [x for x in items if x["domain"] == "table"]
    if hand_items and tbl_items:
        pool = tbl_items if rng.random() < 0.42 else hand_items
    else:
        pool = tbl_items or hand_items
    return pool[int(rng.integers(0, len(pool)))]


def build_split_positive(
    pos_pool: dict[str, list[dict[str, Any]]],
    per_rank: int,
    severity_probs: dict[str, float],
    rng: np.random.Generator,
) -> tuple[np.ndarray, np.ndarray]:
    total = per_rank * len(RANK_CLASSES)
    x = np.empty((total, IMG_SIZE, IMG_SIZE, 3), dtype=np.uint8)
    y = np.empty((total,), dtype=np.uint8)

    sev_names = list(severity_probs.keys())
    sev_weights = np.array([severity_probs[k] for k in sev_names], dtype=np.float64)
    sev_weights /= sev_weights.sum()

    idx = 0
    for rank in RANK_CLASSES:
        cls_id = CLASS_TO_IDX[rank]
        items = pos_pool[rank]
        for _ in range(per_rank):
            ent = _sample_pos_item(items, rng)
            sev = str(rng.choice(sev_names, p=sev_weights))
            x[idx] = synthesize_positive_rgb(ent["ctx"], ent["win_w"], ent["win_h"], ent["pad"], sev, rng)
            y[idx] = cls_id
            idx += 1
    return x, y


def build_split_negative(
    neg_pool: list[dict[str, Any]],
    pos_pool: dict[str, list[dict[str, Any]]],
    count: int,
    rng: np.random.Generator,
) -> tuple[np.ndarray, np.ndarray]:
    x = np.empty((count, IMG_SIZE, IMG_SIZE, 3), dtype=np.uint8)
    y = np.full((count,), BG_INDEX, dtype=np.uint8)
    all_pos = [ent for lst in pos_pool.values() for ent in lst]
    modes = ("real_neg", "full_occluded_pos", "pure_vfx")
    probs = (0.60, 0.22, 0.18)

    for i in range(count):
        mode = str(rng.choice(modes, p=probs))
        neg_item = neg_pool[int(rng.integers(0, len(neg_pool)))] if mode == "real_neg" else None
        pos_item = all_pos[int(rng.integers(0, len(all_pos)))] if mode == "full_occluded_pos" else None
        x[i] = synthesize_negative_rgb(neg_item, pos_item, mode, rng)
    return x, y


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--data-dir", type=Path, default=SCRATCH_DATA_DIR)
    parser.add_argument("--train-per-rank", type=int, default=3200)
    parser.add_argument("--train-neg", type=int, default=16000)
    parser.add_argument("--val-clean-per-rank", type=int, default=120)
    parser.add_argument("--val-heavy-per-rank", type=int, default=300)
    parser.add_argument("--val-neg", type=int, default=4000)
    parser.add_argument("--seed", type=int, default=20261205)
    args = parser.parse_args()

    t0 = time.perf_counter()
    with (args.data_dir / "base_pools.pkl").open("rb") as f:
        pools = pickle.load(f)

    rng_train = np.random.default_rng(args.seed)
    rng_val_clean = np.random.default_rng(args.seed + 101)
    rng_val_heavy = np.random.default_rng(args.seed + 202)
    rng_val_neg = np.random.default_rng(args.seed + 303)

    print("[GEN] Generating training set...")
    tx_pos, ty_pos = build_split_positive(
        pools["train_pos"],
        per_rank=args.train_per_rank,
        severity_probs={"clean": 0.15, "medium": 0.30, "heavy": 0.55},
        rng=rng_train,
    )
    tx_neg, ty_neg = build_split_negative(
        pools["train_neg"], pools["train_pos"], count=args.train_neg, rng=rng_train
    )
    train_x = np.concatenate([tx_pos, tx_neg], axis=0)
    train_y = np.concatenate([ty_pos, ty_neg], axis=0)
    perm = rng_train.permutation(len(train_y))
    train_x = train_x[perm]
    train_y = train_y[perm]

    print("[GEN] Generating read-only validation splits (clean / heavy_vfx / hard_neg)...")
    vc_x, vc_y = build_split_positive(
        pools["val_pos"],
        per_rank=args.val_clean_per_rank,
        severity_probs={"clean": 1.0},
        rng=rng_val_clean,
    )
    vh_x, vh_y = build_split_positive(
        pools["val_pos"],
        per_rank=args.val_heavy_per_rank,
        severity_probs={"heavy": 1.0},
        rng=rng_val_heavy,
    )
    vn_x, vn_y = build_split_negative(
        pools["val_neg"], pools["val_pos"], count=args.val_neg, rng=rng_val_neg
    )

    np.save(args.data_dir / "train_x.npy", train_x)
    np.save(args.data_dir / "train_y.npy", train_y)
    np.save(args.data_dir / "val_clean_x.npy", vc_x)
    np.save(args.data_dir / "val_clean_y.npy", vc_y)
    np.save(args.data_dir / "val_heavy_x.npy", vh_x)
    np.save(args.data_dir / "val_heavy_y.npy", vh_y)
    np.save(args.data_dir / "val_neg_x.npy", vn_x)
    np.save(args.data_dir / "val_neg_y.npy", vn_y)

    summary = {
        "train_total": int(len(train_y)),
        "train_pos": int(len(ty_pos)),
        "train_neg": int(len(ty_neg)),
        "val_clean_total": int(len(vc_y)),
        "val_heavy_total": int(len(vh_y)),
        "val_neg_total": int(len(vn_y)),
        "elapsed_sec": round(time.perf_counter() - t0, 2),
        "img_shape": [IMG_SIZE, IMG_SIZE, 3],
    }
    (args.data_dir / "dataset_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    print("[OK]", json.dumps(summary))


if __name__ == "__main__":
    main()
