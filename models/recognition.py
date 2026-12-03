"""识别结果数据模型（说明书 §8.3 的结果格式，Task 2 只定结构）。

status 取值：CONFIRMED（>=0.90，可进自动确认候选）、
REVIEW（0.70~0.90，需复核）、FAILED（<0.70，不得扣牌）。
状态的判定逻辑在 Task 5 的 confidence 模块里，这里只承载数据。
"""
from __future__ import annotations

from dataclasses import dataclass, field

from models.card import Rank


@dataclass
class RecognitionResult:
    rank: Rank
    confidence: float
    bbox: list[int] = field(default_factory=list)
    status: str = "REVIEW"
