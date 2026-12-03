"""合成测试图生成：只用于没有真实截图时的基础功能验证。

一张合成图 = 深色背景 + 若干张分开的白牌，每张牌左上角写点数，
口径与 vision/templates.py 的模板完全一致。
合成图上的准确率 ≠ 真实游戏截图准确率，测试报告里必须分开写，
这一点在 README 和 TEST_REPORT 里都明说。
"""
from __future__ import annotations

import json
from pathlib import Path

import cv2
import numpy as np

from game_profiles.doudizhu import DISPLAY, normalize_rank
from vision.image_io import write_image

CARD_W, CARD_H, GAP = 100, 140, 12
FONT = cv2.FONT_HERSHEY_SIMPLEX


def make_sheet(ranks, out_path: str | Path) -> Path:
    ranks = [normalize_rank(r) for r in ranks]
    width = GAP + len(ranks) * (CARD_W + GAP)
    height = GAP * 2 + CARD_H
    img = np.full((height, width, 3), (43, 43, 48), dtype=np.uint8)  # 深灰背景，非纯黑
    for i, rank in enumerate(ranks):
        x = GAP + i * (CARD_W + GAP)
        y = GAP
        cv2.rectangle(img, (x, y), (x + CARD_W, y + CARD_H), (255, 255, 255), -1)
        cv2.rectangle(img, (x, y), (x + CARD_W, y + CARD_H), (120, 120, 120), 1)
        text = DISPLAY[rank]
        (tw, th), _ = cv2.getTextSize(text, FONT, 0.9, 2)
        cv2.putText(img, text, (x + 8, y + 8 + th + 4), FONT, 0.9, (0, 0, 0), 2, cv2.LINE_AA)
    out = Path(out_path)
    out.parent.mkdir(parents=True, exist_ok=True)
    write_image(out, img)
    return out


def make_sheet_with_manifest(ranks, out_path: str | Path) -> dict:
    out = make_sheet(ranks, out_path)
    manifest = {"image": str(out), "ranks": [normalize_rank(r) for r in ranks]}
    return manifest
