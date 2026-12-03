"""Task 5 牌点分类（说明书 §8.3：识别牌点数）。

在 TemplateMatcher 的最高分之上再做两件事：
1. 内部代号 → Rank 枚举：BJ→大王、SJ→小王，其余代号与
   Rank 值相同（2/A/.../10/.../3），转不成则返回 None。
2. 算第二名与分差（margin = 最高分 - 第二高分）：分差小说明
   两张模板都很像、结果含糊，供以后人工复核参考；分差不改
   置信度本身，置信度仍是最高分。
分类失败（匹配不到有限分、代号转不成）返回 rank=None，
调用方（管线）据此丢弃该框并记入调试信息，不编点数。
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Optional

import numpy as np

from models.card import Rank
from vision.template_matcher import TemplateMatcher
from vision.templates import TEMPLATE_H, TEMPLATE_W

_INTERNAL_TO_RANK = {"BJ": Rank.BIG_JOKER, "SJ": Rank.SMALL_JOKER}


@dataclass
class Classification:
    rank: Optional[Rank]
    confidence: float
    best_rank_code: Optional[str] = None
    second_rank_code: Optional[str] = None
    second_score: float = 0.0
    margin: float = 0.0
    box: tuple[int, int, int, int] = (0, 0, 0, 0)


def internal_to_rank(code: Optional[str]) -> Optional[Rank]:
    if code is None:
        return None
    if code in _INTERNAL_TO_RANK:
        return _INTERNAL_TO_RANK[code]
    try:
        return Rank(code)
    except ValueError:
        return None


class CardClassifier:
    def __init__(self, matcher: Optional[TemplateMatcher] = None) -> None:
        self.matcher = matcher if matcher is not None else TemplateMatcher()

    def classify(self, gray: np.ndarray, box: tuple[int, int, int, int]) -> Classification:
        x, y, w, h = box
        x0, y0 = max(0, x - 6), max(0, y - 6)
        region = gray[y0:y0 + TEMPLATE_H + 36, x0:x0 + TEMPLATE_W + 36]
        scored = self.matcher.match_all_scores(region)
        if not scored:
            return Classification(rank=None, confidence=0.0, box=box)
        scored.sort(key=lambda item: item[1], reverse=True)
        best_code, best_score = scored[0]
        second_code, second_score = scored[1] if len(scored) > 1 else (None, 0.0)
        return Classification(
            rank=internal_to_rank(best_code),
            confidence=best_score,
            best_rank_code=best_code,
            second_rank_code=second_code,
            second_score=second_score,
            margin=best_score - second_score,
            box=box,
        )
