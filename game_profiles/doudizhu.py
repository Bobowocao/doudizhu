"""标准斗地主牌型定义。

54 张：大王 1、小王 1，其余 13 种点数各 4 张。
显示顺序固定为：大、小、2、A、K、Q、J、10、9、8、7、6、5、4、3
本文件只放静态规则，不依赖任何识别或界面代码。
"""
from __future__ import annotations

# 内部代号 -> 显示名
RANKS = ["BJ", "SJ", "2", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "3"]
DISPLAY = {
    "BJ": "大", "SJ": "小", "2": "2", "A": "A", "K": "K", "Q": "Q",
    "J": "J", "10": "10", "9": "9", "8": "8", "7": "7",
    "6": "6", "5": "5", "4": "4", "3": "3",
}
# 显示名 -> 内部代号（“大王/小王”也接受）
DISPLAY_TO_RANK = {"大": "BJ", "大王": "BJ", "小": "SJ", "小王": "SJ"}
DISPLAY_TO_RANK.update({r: r for r in RANKS if r not in ("BJ", "SJ")})

INITIAL_COUNTS = {"BJ": 1, "SJ": 1}
INITIAL_COUNTS.update({r: 4 for r in RANKS[2:]})

TOTAL_CARDS = sum(INITIAL_COUNTS.values())  # 54


def initial_counts() -> dict[str, int]:
    return dict(INITIAL_COUNTS)


def normalize_rank(value: str) -> str:
    """接受内部代号或显示名，统一转内部代号；无法识别则抛 ValueError。"""
    v = str(value).strip()
    if v in RANKS:
        return v
    if v in DISPLAY_TO_RANK:
        return DISPLAY_TO_RANK[v]
    raise ValueError(f"未知点数: {value!r}")


def display_name(rank: str) -> str:
    return DISPLAY[normalize_rank(rank)]
