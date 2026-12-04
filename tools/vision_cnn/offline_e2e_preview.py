#!/usr/bin/env python3
"""Offline PyTorch end-to-end preview mirroring Swift CoreMLVFXRescueTests before pushing to macOS CI."""

from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np
import torch

PROJECT_ROOT = Path(__file__).resolve().parent.parent.parent
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

from tools.vision_cnn.config import BG_INDEX, CALIBRATED_H, CALIBRATED_W, CLASSES, IMG_SIZE, SCRATCH_DATA_DIR
from tools.vision_cnn.model import CardRankMicroCNN


def bilinear_resize_40_batch(img_bgr: np.ndarray, windows: list[tuple[int, int, int, int]]) -> np.ndarray:
    """Exact mirror of Swift CoreMLCardVisionEngine bilinear sampling + BGR->RGB / 255.0."""
    ih, iw = img_bgr.shape[:2]
    s = IMG_SIZE
    out = np.empty((len(windows), 3, s, s), dtype=np.float32)
    grid = (np.arange(s, dtype=np.float64) + 0.5)
    for idx, (wx, wy, ww, wh) in enumerate(windows):
        sx = wx + grid * (ww / s) - 0.5
        sy = wy + grid * (wh / s) - 0.5
        x0 = np.clip(np.floor(sx).astype(np.int64), 0, iw - 1)
        x1 = np.minimum(iw - 1, x0 + 1)
        wx_f = np.clip(sx - x0, 0.0, 1.0)[None, :, None]
        y0 = np.clip(np.floor(sy).astype(np.int64), 0, ih - 1)
        y1 = np.minimum(ih - 1, y0 + 1)
        wy_f = np.clip(sy - y0, 0.0, 1.0)[:, None, None]

        p00 = img_bgr[y0[:, None], x0[None, :]].astype(np.float64)
        p10 = img_bgr[y0[:, None], x1[None, :]].astype(np.float64)
        p01 = img_bgr[y1[:, None], x0[None, :]].astype(np.float64)
        p11 = img_bgr[y1[:, None], x1[None, :]].astype(np.float64)

        bgr = (
            p00 * (1.0 - wx_f) * (1.0 - wy_f)
            + p10 * wx_f * (1.0 - wy_f)
            + p01 * (1.0 - wx_f) * wy_f
            + p11 * wx_f * wy_f
        ) / 255.0
        rgb = bgr[:, :, ::-1].transpose(2, 0, 1)
        out[idx] = rgb.astype(np.float32)
    return out


def sliding_window_nms(
    model: torch.nn.Module,
    img_bgr: np.ndarray,
    windows: list[tuple[int, int, int, int]],
    nms_dist_x: float,
) -> list[tuple[str, float, float, float]]:
    arr = bilinear_resize_40_batch(img_bgr, windows)
    batch = torch.from_numpy(arr)
    with torch.inference_mode():
        probs = torch.softmax(model(batch), dim=-1).numpy()

    hits = []
    for i, (wx, wy, ww, wh) in enumerate(windows):
        p = probs[i]
        order = np.argsort(p)
        top1_idx = int(order[-1])
        top1 = float(p[top1_idx])
        top2 = float(p[int(order[-2])])
        margin = top1 - top2
        if top1_idx != BG_INDEX and top1 >= 0.85 and margin >= 0.25:
            hits.append((CLASSES[top1_idx], top1, margin, wx + ww * 0.5))

    hits.sort(key=lambda t: (t[1], t[2]), reverse=True)
    selected = []
    for cand in hits:
        if not any(abs(sel[3] - cand[3]) < nms_dist_x for sel in selected):
            selected.append(cand)
    selected.sort(key=lambda t: t[3])
    return selected


def main() -> None:
    ckpt = torch.load(SCRATCH_DATA_DIR / "best_card_cnn.pt", map_location="cpu")
    model = CardRankMicroCNN()
    model.load_state_dict(ckpt["state_dict"])
    model.eval()
    print("[CKPT]", ckpt["metrics"])

    preview_npz = np.load(SCRATCH_DATA_DIR / "preview_images.npz")
    f05_vfx = preview_npz["f05_vfx"]
    f01_vfx = preview_npz["f01_vfx"]
    blast = preview_npz["blast"]

    tbl_wins = [(wx, 265, 72, 90) for wx in range(410, 1040 - 72 + 1, 6)]
    res_f05 = sliding_window_nms(model, f05_vfx, tbl_wins, nms_dist_x=44.0)
    print("[PREVIEW f05 VFX]", [(r[0], round(r[1], 3), round(r[2], 3)) for r in res_f05])

    hand_wins = [(wx, wy, 96, 120) for wy in (709, 647) for wx in range(130, 2370 - 96 + 1, 6)]
    res_f01 = sliding_window_nms(model, f01_vfx, hand_wins, nms_dist_x=76.0)
    print(f"[PREVIEW f01 Hand VFX] count={len(res_f01)} ranks={[r[0] for r in res_f01]} minConf={min(r[1] for r in res_f01):.3f}")

    res_blast = sliding_window_nms(model, blast, tbl_wins, nms_dist_x=44.0)
    print(f"[PREVIEW Full Blast] count={len(res_blast)} hits={res_blast}")


if __name__ == "__main__":
    main()
