"""Task 5 牌面定位（说明书 §8.3：定位需要识别的牌面区域）。

不另写一套轮廓逻辑：直接复用旧识别器 vision/recognizer.py
里已经实测过的 _find_cards（二值图找白色矩形、面积与长宽比
过滤、重叠去重、按 x 排序）。本模块只是给它一个说明书 §8
的名字和干净的公开接口；旧文件不动，轮廓逻辑仍只有一份。
返回：[(x, y, w, h), ...]，按 x 从左到右；找不到返回 []，
不编造框。
"""
from __future__ import annotations

import numpy as np

from vision.recognizer import TemplateRecognizer


class CardDetector:
    def __init__(self) -> None:
        # 只借它的定位方法，不走它的整条识别路（分类在 classifier 里）。
        self._recognizer = TemplateRecognizer()

    def detect(self, binary: np.ndarray) -> list[tuple[int, int, int, int]]:
        return self._recognizer._find_cards(binary)


def detect_cards(binary: np.ndarray) -> list[tuple[int, int, int, int]]:
    return CardDetector().detect(binary)
