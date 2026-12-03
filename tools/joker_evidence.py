"""从离线手牌字形候选中提取竖排大小王与墨色证据。"""
from __future__ import annotations

import cv2
import numpy as np


def inspect_joker(roi: np.ndarray, box: tuple[int, int, int, int]) -> dict:
    """验证同列五段墨迹，再报告红黑一致性及可判定点数。"""
    x, y, w, h = box
    height, width = roi.shape[:2]
    if min(x, y) < 0 or min(w, h) <= 0 or x + w > width or y + h > height:
        raise ValueError("Joker 候选框超出手牌 ROI")
    margin = round(0.25 * h)
    left, right = max(0, x - margin), min(width, x + w + margin)
    bottom = min(height, y + round(6.25 * h))
    tile = roi[y:bottom, left:right].astype(np.int16)
    blue, green, red = np.moveaxis(tile, -1, 0)
    dark = (tile.max(axis=2) <= 115) & (tile.max(axis=2) - tile.min(axis=2) <= 55)
    red_ink = (red >= 60) & (red - green >= 28) & (red - blue >= 22) & (green <= 135)
    _, labels, stats, centers = cv2.connectedComponentsWithStats((dark | red_ink).astype(np.uint8))
    center_x = x - left + w / 2
    bands = []
    ink_height, ink_center_y = h, 0.50 * h
    for index in range(5):
        expected_y = ink_center_y + 1.18 * index * ink_height
        eligible = []
        for component, (cx, cy, cw, ch, area) in enumerate(stats[1:].tolist(), 1):
            mx, my = centers[component]
            if (abs(mx - center_x) <= 0.30 * h and abs(my - expected_y) <= 0.29 * ink_height
                    and 0.55 * ink_height <= cw <= 1.35 * ink_height
                    and 0.67 * ink_height <= ch <= 1.27 * ink_height
                    and area >= 0.14 * cw * ch and cy + ch <= bottom - y):
                eligible.append((abs(my - expected_y), component, cx, cy, cw, ch, area))
        if not eligible:
            if index >= 2:
                occ_top = round(expected_y - 0.55 * ink_height)
                occ_bottom = round(expected_y + 0.55 * ink_height)
                if 0 <= occ_top < occ_bottom <= tile.shape[0] and y + occ_bottom <= height:
                    occ_patch = tile[occ_top:occ_bottom]
                    ob, og, or_ = np.moveaxis(occ_patch, -1, 0)
                    warm = (or_ >= 115) & (or_ - og >= 12) & (og - ob >= 23) & (or_ - ob >= 45)
                    pale = (occ_patch.min(axis=2) >= 135) & ((occ_patch.max(axis=2) - occ_patch.min(axis=2)) <= 55)
                    warm_fraction = float(warm.mean())
                    pale_fraction = float(pale.mean())
                    fractions = [band["red_fraction"] for band in bands]
                    if warm_fraction >= 0.15 and pale_fraction <= 0.65:
                        evidence = {
                            "missing_band_index": index,
                            "warm_fraction": round(warm_fraction, 4),
                            "pale_fraction": round(pale_fraction, 4),
                        }
                        if min(fractions) >= 0.75:
                            return {
                                "rank": "BJ",
                                "status": "occluded_consistent_red",
                                "bands": bands,
                                "occlusion_evidence": evidence,
                            }
                        if max(fractions) <= 0.18:
                            return {
                                "rank": "SJ",
                                "status": "occluded_consistent_dark",
                                "bands": bands,
                                "occlusion_evidence": evidence,
                            }
            return {"rank": None, "status": "incomplete_stack", "bands": bands}
        _, component, cx, cy, cw, ch, area = min(eligible)
        if index == 0:
            ink_height = ch
            ink_center_y = centers[component][1]
        red_fraction = float(np.count_nonzero(red_ink & (labels == component)) / area)
        bands.append({"box": [left + cx, y + cy, cw, ch], "red_fraction": red_fraction})
    fractions = [band["red_fraction"] for band in bands]
    if min(fractions) >= 0.75:
        return {"rank": "BJ", "status": "consistent_red", "bands": bands}
    if max(fractions) <= 0.18:
        return {"rank": "SJ", "status": "consistent_dark", "bands": bands}
    return {"rank": None, "status": "mixed_ink", "bands": bands}
