"""识别器接口：识别模块必须独立，方便以后更换模型。

任何新模型（YOLO、分类网络、OCR）只要实现 recognize(image_path)
并返回 List[CardDetection]，即可替换 vision/recognizer.py，
记牌状态（state/counter.py）一行不用改。
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Protocol


@dataclass
class CardDetection:
    rank: str  # 内部代号，如 BJ / SJ / 2 / A / 10
    confidence: float  # 0~1
    bbox: list[int] | None = None  # [x, y, w, h]


class Recognizer(Protocol):
    def recognize(self, image_path: str) -> list[CardDetection]:
        ...
