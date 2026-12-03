"""Task 3 记牌状态与扣牌核心逻辑（说明书 §6，新增文件）。

边界（用户 Task 3 明确要求）：
- 只管数字：不做 UI、不做截图识别、不做 AI、不进入 Task 4。
- 不动旧代码：本文件不导入、不修改 state/counter.py（旧计数器）；
  旧计数器继续存在，两套代码暂时并存，不为统一接口重构旧模块。
- 规则只从 game_profiles/doudizhu.json 加载：本文件不写死任何点数
  或初始牌数；加载时用 game_profiles/registry.load_profile() 校验，
  牌数和不是 54 就在构造时报错、不能继续。
- 失败零改动：扣牌前先把合法性全部验完（输入类型、点数存在、
  每种点数余量），任一项不过就整次拒绝，返回 None，剩余牌数、
  事件记录、撤销栈三项都不变；只有全部通过才扣牌并记事件。

撤销与重置的区别（不要混为一谈）：
- undo_last()：只恢复最近一次成功扣牌，别的扣牌不动；
  原扣牌事件留在审计日志里不删，另记一条撤销记录说明恢复了什么。
- reset()：整局清零，回到初始 54 张，同时清空事件、撤销栈、
  撤销记录，相当于新开一局；撤销栈里不再有可撤销的旧局事件。

事件记录（审计日志，只追加、不删除）：
- 每条扣牌事件含：唯一事件号、扣了哪些牌（按传入顺序）、
  按点数汇总、扣牌时间、来源标注。
- 每条撤销记录含：原事件号、恢复了哪些牌、按点数汇总、撤销时间。
"""
from __future__ import annotations

import copy
from collections import Counter
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Optional, Union

from game_profiles.registry import DEFAULT_PROFILE_PATH, load_profile
from models.card import Card, Rank

# 扣牌输入接受的类型：点名字符串、Rank 枚举、Card 对象。
# 注意：remove_cards() 只接受 list/tuple；单个字符串、dict、set、
# 数字、None、布尔值一律算非法输入，整次拒绝。
RankInput = Union[str, Rank, Card]


@dataclass(frozen=True)
class DeductionEvent:
    """一次成功扣牌的审计记录。"""

    event_id: str
    cards: tuple[str, ...] = ()
    counts: dict[str, int] = field(default_factory=dict)
    created_at: str = ""
    source: str = ""

    def to_dict(self) -> dict:
        return {
            "event_id": self.event_id,
            "cards": list(self.cards),
            "counts": dict(self.counts),
            "created_at": self.created_at,
            "source": self.source,
        }


@dataclass(frozen=True)
class UndoRecord:
    """一次撤销的记录：说明按哪条原事件恢复了哪些牌。"""

    original_event_id: str
    restored_cards: tuple[str, ...] = ()
    restored_counts: dict[str, int] = field(default_factory=dict)
    undone_at: str = ""

    def to_dict(self) -> dict:
        return {
            "original_event_id": self.original_event_id,
            "restored_cards": list(self.restored_cards),
            "restored_counts": dict(self.restored_counts),
            "undone_at": self.undone_at,
        }


def _normalize_rank(value: object) -> Optional[str]:
    """把输入转成点名字符串；转不成返回 None（调用方据此拒绝）。"""
    if isinstance(value, Card):
        rank = value.rank
        return rank.value if isinstance(rank, Rank) else None
    if isinstance(value, Rank):
        return value.value
    if isinstance(value, str):
        return value
    return None


def _now_iso() -> str:
    return datetime.now().astimezone().isoformat()


class CardCounter:
    """Task 3 新计数器（与 state/counter.py 的旧计数器并存、互不干扰）。

    失败约定：remove_card()/remove_cards() 在输入非法、点数不存在、
    余量不足时返回 None，不抛异常、不改任何状态。调用方用返回值
    就能判断成功与否，再用 get_remaining()/get_events() 核对。
    """

    def __init__(self, profile_path: str | Path | None = None) -> None:
        profile = load_profile(profile_path or DEFAULT_PROFILE_PATH)
        initial = profile["initial_counts"]
        # 只校验类型，不写死牌数：和必须是 54 由 registry.load_profile 保证。
        if not isinstance(initial, dict) or any(
            not isinstance(v, int) or isinstance(v, bool) or v < 0
            for v in initial.values()
        ):
            raise ValueError("规则配置 initial_counts 必须是点数到非负整数的映射")
        self._rank_order: list[str] = list(profile["ranks"])
        self._initial_counts: dict[str, int] = dict(initial)
        self._remaining: dict[str, int] = dict(initial)
        self._events: list[DeductionEvent] = []
        self._undo_stack: list[DeductionEvent] = []
        self._undo_records: list[UndoRecord] = []

    # ---- 查询（返回的都是副本，外部改不动内部状态）----

    def get_remaining(self) -> dict[str, int]:
        return {rank: self._remaining[rank] for rank in self._rank_order}

    def get_played(self) -> dict[str, int]:
        return {
            rank: self._initial_counts[rank] - self._remaining[rank]
            for rank in self._rank_order
        }

    def total_remaining(self) -> int:
        return sum(self._remaining.values())

    def total_played(self) -> int:
        return sum(self._initial_counts.values()) - self.total_remaining()

    def remaining_for(self, rank: RankInput) -> int:
        name = _normalize_rank(rank)
        if name is None or name not in self._remaining:
            raise ValueError(f"不存在的点数：{rank!r}")
        return self._remaining[name]

    def get_events(self) -> list[DeductionEvent]:
        return copy.deepcopy(self._events)

    def get_undo_stack(self) -> list[DeductionEvent]:
        """还可撤销的扣牌事件（按扣牌顺序），返回副本。"""
        return copy.deepcopy(self._undo_stack)

    def get_undo_records(self) -> list[UndoRecord]:
        return copy.deepcopy(self._undo_records)

    def get_snapshot(self) -> dict:
        """状态快照：返回全新字典，改它不影响计数器内部。"""
        return {
            "rank_order": list(self._rank_order),
            "initial_counts": dict(self._initial_counts),
            "remaining": self.get_remaining(),
            "played": self.get_played(),
            "total_remaining": self.total_remaining(),
            "total_played": self.total_played(),
            "events": [e.to_dict() for e in self._events],
            "undo_stack_size": len(self._undo_stack),
            "undo_records": [r.to_dict() for r in self._undo_records],
        }

    # ---- 扣牌（先验后扣，失败返回 None 且零改动）----

    def remove_card(self, card: RankInput, source: str = "") -> Optional[DeductionEvent]:
        return self.remove_cards([card], source=source)

    def remove_cards(
        self, cards: object, source: str = ""
    ) -> Optional[DeductionEvent]:
        # 1) 容器类型：只接受 list/tuple；str/dict/set/None/数字一律非法。
        #    特别防 str：字符串会被逐字拆开，必须先拦住。
        if not isinstance(cards, (list, tuple)) or len(cards) == 0:
            return None
        # 2) 逐项转点数名，转不成或不在规则里的点数一律非法。
        names: list[str] = []
        for item in cards:
            name = _normalize_rank(item)
            if name is None or name not in self._remaining:
                return None
            names.append(name)
        # 3) 按点数汇总后验余量：任一点数超量就整次拒绝。
        wanted = Counter(names)
        for rank, count in wanted.items():
            if count > self._remaining[rank]:
                return None
        # 全部通过后才动手改状态。
        for rank, count in wanted.items():
            self._remaining[rank] -= count
        event = DeductionEvent(
            event_id=f"deduct-{len(self._events) + 1:04d}",
            cards=tuple(names),
            counts=dict(wanted),
            created_at=_now_iso(),
            source=source,
        )
        self._events.append(event)
        self._undo_stack.append(event)
        return copy.deepcopy(event)

    # ---- 撤销：只恢复最近一次；重置：整局回到初始 ----

    def undo_last(self) -> Optional[UndoRecord]:
        """撤销最近一次成功扣牌。无可撤销时返回 None，不改状态。"""
        if not self._undo_stack:
            return None
        event = self._undo_stack.pop()
        for rank, count in event.counts.items():
            self._remaining[rank] += count
        record = UndoRecord(
            original_event_id=event.event_id,
            restored_cards=tuple(event.cards),
            restored_counts=dict(event.counts),
            undone_at=_now_iso(),
        )
        self._undo_records.append(record)
        return copy.deepcopy(record)

    def reset(self) -> None:
        """重置整局：回到初始 54 张，清空事件、撤销栈、撤销记录。"""
        self._remaining = dict(self._initial_counts)
        self._events = []
        self._undo_stack = []
        self._undo_records = []
