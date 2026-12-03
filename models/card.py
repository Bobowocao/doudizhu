"""扑克牌数据模型（说明书 §4，Task 2）。

第一版只统计点数，不识别花色；Card 保留 suit 字段供以后扩展。
Rank 的值就是显示名（大王/小王/2/.../3），与 doudizhu.json 的
ranks 完全一致，避免两套名字口径。
"""
from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from typing import Optional


class Rank(str, Enum):
    BIG_JOKER = "大王"
    SMALL_JOKER = "小王"
    TWO = "2"
    ACE = "A"
    KING = "K"
    QUEEN = "Q"
    JACK = "J"
    TEN = "10"
    NINE = "9"
    EIGHT = "8"
    SEVEN = "7"
    SIX = "6"
    FIVE = "5"
    FOUR = "4"
    THREE = "3"


# 固定显示顺序，与 doudizhu.json 的 ranks 顺序一致
RANK_ORDER = [r.value for r in Rank]


@dataclass(frozen=True)
class Card:
    rank: Rank
    suit: Optional[str] = None
