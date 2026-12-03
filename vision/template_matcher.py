"""Task 5 模板匹配（说明书 §8.1 第二优先级，复用现有模板库）。

模板直接复用 vision/templates.py 的 build_templates()（56x56
白底黑字点数图，与合成图同口径），本模块不重画模板。
匹配方法：cv2.matchTemplate + TM_CCOEFF_NORMED，取最高分。
- 匹配区：沿用旧识别器实测有效的办法——牌框向外扩 6 像素、
  取一块比模板大 36 像素的区域做滑动匹配，容忍轮廓框与真实
  牌面边缘差 1~3 像素；直接定点裁剪曾让小王掉到 0.56，滑动后 0.86。
- 分数处理：nan/无穷分按 0 计、负分钳到 0、上限钳到 1；
  全部模板都算不出有限分时返回 (None, 0.0)，不编一个点数。
- 返回的点数是旧内部代号（BJ/SJ/2/...），转 Rank 枚举是
  classifier 的事，本模块不管显示名。
"""
from __future__ import annotations

from typing import Optional

import cv2
import numpy as np

from vision.templates import TEMPLATE_H, TEMPLATE_W, build_templates


class TemplateMatcher:
    def __init__(self, templates: Optional[dict] = None) -> None:
        self.templates = templates if templates is not None else build_templates()

    def match_region(self, region: np.ndarray) -> tuple[Optional[str], float]:
        """在已扩大的灰度区域里滑模板，返回 (内部代号, 最高分)。"""
        if region is None or region.size == 0:
            return None, 0.0
        if region.shape[0] < TEMPLATE_H or region.shape[1] < TEMPLATE_W:
            return None, 0.0
        best_rank, best_score = None, -1.0
        for rank, tmpl in self.templates.items():
            res = cv2.matchTemplate(region, tmpl, cv2.TM_CCOEFF_NORMED)
            _, score, _, _ = cv2.minMaxLoc(res)
            score = float(score)
            if np.isfinite(score) and score > best_score:
                best_score, best_rank = score, rank
        if best_rank is None:
            return None, 0.0
        return best_rank, max(0.0, min(1.0, best_score))

    def match_all_scores(self, region: np.ndarray) -> list[tuple[str, float]]:
        """返回全部模板的有限分（已钳到 0~1），供分类器算第二名与分差。"""
        if region is None or region.size == 0:
            return []
        if region.shape[0] < TEMPLATE_H or region.shape[1] < TEMPLATE_W:
            return []
        scored: list[tuple[str, float]] = []
        for rank, tmpl in self.templates.items():
            res = cv2.matchTemplate(region, tmpl, cv2.TM_CCOEFF_NORMED)
            _, score, _, _ = cv2.minMaxLoc(res)
            score = float(score)
            if np.isfinite(score):
                scored.append((rank, max(0.0, min(1.0, score))))
        return scored

    def match_card(self, gray: np.ndarray, box: tuple[int, int, int, int]) -> tuple[Optional[str], float]:
        """按牌框取扩大区域再匹配；框越界时按图边裁，不抛异常。"""
        x, y, w, h = box
        x0, y0 = max(0, x - 6), max(0, y - 6)
        region = gray[y0:y0 + TEMPLATE_H + 36, x0:x0 + TEMPLATE_W + 36]
        return self.match_region(region)
