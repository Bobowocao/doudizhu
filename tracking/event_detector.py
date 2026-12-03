"""Task 6 出牌事件推断与计数器同步（说明书 §9.3、§9.4、§9.5）。

数据流（只走这条路，不绕过）：
  识别结果 → Snapshot（快照，不是事件）
  → 比较前后快照 → SnapshotDiff
  → 按推断规则判状态 → 只有 CONFIRMED 才调新计数器
  → 计数器成功才记历史、更新基准快照

推断规则（保守优先，宁可停不可错）：
- BASELINE：第一张快照只作基准，不推断、不扣牌。
- DUPLICATE：同一文件哈希再导入，整次忽略，不更新基准、不扣牌。
- OUT_OF_ORDER：新快照时间戳早于上一张，整次忽略，不更新基准、
  不扣牌、不记为已见（下次再导仍按异常处理，不被去重掩盖）。
- NO_CHANGE：已确认牌完全相同（哈希不同也算），更新基准，不扣牌。
- TABLE_CLEARED：桌面已确认牌从非空变为空，更新基准，不扣牌；
  这是换轮/结算后的正常清桌，不是出牌。
- CONFIRMED：只有同时满足——无不确定牌、无缺失状态、只新增牌
  （无减少牌）、新增牌在计数器余量内——才扣牌。新增牌就是
  本次出牌事件（快照语义为“桌面出牌区”，新增 = 新打出的牌）。
- UNCERTAIN：以下任一情况都不自动扣牌，进人工复核、置不完整：
  快照里有 REVIEW/FAILED 牌；快照观测不完整（有候选被丢弃）；
  只减少牌且桌面未空；又增又减（可能漏了多次出牌或清桌交错）；
  已处于不完整状态。不完整状态下，后续自动推断一律暂停，直到
  人工确认或重置。
- INCONSISTENT：新增牌超出计数器余量，或计数器调用失败；
  不扣牌、置不完整、进复核。
- 手动提交事件（submit_event）与人工确认（confirm_pending）：
  同一事件号再提交算 DUPLICATE，不重复扣牌；人工确认只扣
  复核项里已写明的候选牌，候选为空时不扣、不编牌。

与计数器的同步：
- 只用新计数器 state/card_counter.py，不用旧计数器；
  旧计数器及其 0.60 阈值一行不改。
- 撤销时先核对计数器撤销栈顶事件号是否等于本跟踪器最后
  一次成功事件的计数器事件号；对不上说明计数器在跟踪器
  之外被动过，整次撤销拒绝，计数器和历史都不动，并置不完整。
- 撤销不释放事件号：已撤销的事件号仍在去重集里，防止
  同一事件号被再次提交而重复扣牌；重做请用新事件号。

P0-A 不完整观测：
- 只要任意一侧快照有候选被丢弃（boxes_dropped > 0 或有丢弃证据），
  整张快照就是不完整观测，绝不作为可靠基准、绝不参与自动扣牌，
  也不得只扣其中识别成功的部分。
- 第一张就是不完整观测时，不作为正常可靠基准静默接受，返回
  UNCERTAIN 并进入待复核，且不推进 _prev，避免下一张绕过不完整
  状态重新进入 BASELINE 分支。
"""
from __future__ import annotations

import copy
from dataclasses import dataclass, field
from typing import Optional

from state.card_counter import CardCounter
from tracking.deduplicator import Deduplicator
from tracking.snapshot import Snapshot
from tracking.snapshot_comparator import SnapshotDiff, compare_snapshots

BASELINE = "BASELINE"
NO_CHANGE = "NO_CHANGE"
TABLE_CLEARED = "TABLE_CLEARED"
DUPLICATE = "DUPLICATE"
OUT_OF_ORDER = "OUT_OF_ORDER"
CONFIRMED = "CONFIRMED"
UNCERTAIN = "UNCERTAIN"
INCONSISTENT = "INCONSISTENT"


def _block_reason(prev: Optional[Snapshot], curr: Optional[Snapshot]) -> str:
    """生成可追溯的整次阻断说明，区分不完整观测与不确定牌。"""
    parts: list[str] = []
    for label, snap in (("前一张快照", prev), ("当前快照", curr)):
        if snap is None:
            continue
        if snap.has_dropped_candidates:
            parts.append(f"{label}观测不完整（丢弃 {snap.boxes_dropped} 个候选）")
        uncertain = snap.uncertain_results()
        if uncertain:
            parts.append(f"{label}含 {len(uncertain)} 张不确定牌")
    if not parts:
        parts.append("快照含不确定信息")
    return "；".join(parts) + "，整次转移不自动扣牌"


def _first_incomplete_reason(snapshot: Snapshot) -> str:
    return f"第一张快照观测不完整（丢弃 {snapshot.boxes_dropped} 个候选），不作为可靠基准，进入待复核"


@dataclass
class EventInference:
    status: str
    event_id: Optional[str] = None
    cards: list[str] = field(default_factory=list)
    counts: dict[str, int] = field(default_factory=dict)
    reason: str = ""
    counter_event_id: Optional[str] = None
    pending_id: Optional[str] = None
    diff: Optional[SnapshotDiff] = None

    def to_dict(self) -> dict:
        return {
            "status": self.status,
            "event_id": self.event_id,
            "cards": list(self.cards),
            "counts": dict(self.counts),
            "reason": self.reason,
            "counter_event_id": self.counter_event_id,
            "pending_id": self.pending_id,
            "diff": self.diff.to_dict() if self.diff else None,
        }


@dataclass
class PendingItem:
    pending_id: str
    reason: str
    proposed_cards: list[str] = field(default_factory=list)
    proposed_counts: dict[str, int] = field(default_factory=dict)
    prev_snapshot: Optional[Snapshot] = None
    curr_snapshot: Optional[Snapshot] = None

    def to_dict(self) -> dict:
        return {
            "pending_id": self.pending_id,
            "reason": self.reason,
            "proposed_cards": list(self.proposed_cards),
            "proposed_counts": dict(self.proposed_counts),
            "prev_snapshot_id": self.prev_snapshot.snapshot_id if self.prev_snapshot else None,
            "curr_snapshot_id": self.curr_snapshot.snapshot_id if self.curr_snapshot else None,
            "prev_observation_complete": self.prev_snapshot.observation_complete if self.prev_snapshot else None,
            "curr_observation_complete": self.curr_snapshot.observation_complete if self.curr_snapshot else None,
            "prev_boxes_dropped": self.prev_snapshot.boxes_dropped if self.prev_snapshot else 0,
            "curr_boxes_dropped": self.curr_snapshot.boxes_dropped if self.curr_snapshot else 0,
        }


class EventDetector:
    """快照跟踪器：持有基准快照、去重器、计数器、历史与复核队列。"""

    def __init__(self, counter: Optional[CardCounter] = None) -> None:
        self.counter: CardCounter = counter if counter is not None else CardCounter()
        self.deduplicator = Deduplicator()
        self._prev: Optional[Snapshot] = None
        self._last_timestamp: Optional[float] = None
        self._history: list[EventInference] = []
        self._pending: list[PendingItem] = []
        self._incomplete = False
        self._event_seq = 0
        self._pending_seq = 0

    # ---- 查询（返回副本）----

    @property
    def prev_snapshot(self) -> Optional[Snapshot]:
        return self._prev

    @property
    def is_incomplete(self) -> bool:
        return self._incomplete

    def get_history(self) -> list[EventInference]:
        return copy.deepcopy(self._history)

    def get_pending(self) -> list[PendingItem]:
        return copy.deepcopy(self._pending)

    def get_counter_remaining(self) -> dict[str, int]:
        return self.counter.get_remaining()

    # ---- 内部工具 ----

    def _next_event_id(self) -> str:
        while True:
            self._event_seq += 1
            event_id = f"evt-{self._event_seq:04d}"
            if not self.deduplicator.is_duplicate_event(event_id):
                return event_id

    def _add_pending(self, reason: str, proposed_cards: list[str], prev: Optional[Snapshot], curr: Optional[Snapshot]) -> PendingItem:
        self._pending_seq += 1
        counts: dict[str, int] = {}
        for rank in proposed_cards:
            counts[rank] = counts.get(rank, 0) + 1
        item = PendingItem(
            pending_id=f"pending-{self._pending_seq:04d}",
            reason=reason,
            proposed_cards=list(proposed_cards),
            proposed_counts=counts,
            prev_snapshot=prev,
            curr_snapshot=curr,
        )
        self._pending.append(item)
        return item

    def _counter_can_deduct(self, cards: list[str]) -> Optional[str]:
        """返回不能扣的原因，None 表示余量够。"""
        remaining = self.counter.get_remaining()
        wanted: dict[str, int] = {}
        for rank in cards:
            wanted[rank] = wanted.get(rank, 0) + 1
        for rank, count in wanted.items():
            if rank not in remaining:
                return f"点数不存在：{rank}"
            if count > remaining[rank]:
                return f"点数 {rank} 余量 {remaining[rank]} 张，不够扣 {count} 张"
        return None

    # ---- 主入口：导入一张快照 ----

    def ingest(self, snapshot: Snapshot) -> EventInference:
        # 1) 重复截图：同一哈希再导入，整次忽略。
        if self.deduplicator.is_duplicate_image(snapshot.image_hash):
            return EventInference(status=DUPLICATE, reason="同一文件哈希已导入过，不重复处理")
        # 2) 时间顺序异常：时间戳早于上一张，整次忽略，不记为已见。
        if (
            self._prev is not None
            and snapshot.timestamp is not None
            and self._last_timestamp is not None
            and snapshot.timestamp < self._last_timestamp
        ):
            item = self._add_pending("时间戳早于上一张快照，疑似旧截图乱序导入", [], self._prev, snapshot)
            return EventInference(status=OUT_OF_ORDER, reason=item.reason, pending_id=item.pending_id)
        # 通过前两关后，才记为已见。
        self.deduplicator.mark_image(snapshot.image_hash)
        # 3) 已不完整：后续自动推断一律暂停，直到人工确认或重置。
        #    放在“第一张”判断之前：第一张被阻断后 _prev 仍为空，
        #    必须让下一张也停留在不完整状态，不能绕过重新进入 BASELINE。
        if self._incomplete:
            item = self._add_pending("跟踪状态已标记不完整，自动推断暂停，需人工确认或重置", [], self._prev, snapshot)
            return EventInference(status=UNCERTAIN, reason=item.reason, pending_id=item.pending_id)
        # 4) 第一张快照：只作基准；若观测不完整，整次阻断，不作为可靠基准。
        if self._prev is None:
            if snapshot.has_dropped_candidates:
                self._incomplete = True
                reason = _first_incomplete_reason(snapshot)
                item = self._add_pending(reason, [], None, snapshot)
                return EventInference(status=UNCERTAIN, reason=reason, pending_id=item.pending_id)
            self._prev = snapshot
            self._last_timestamp = snapshot.timestamp
            return EventInference(status=BASELINE, reason="第一张快照只作基准，不推断出牌")
        prev = self._prev
        diff = compare_snapshots(prev, snapshot)
        # 5) 有不确定牌或不完整观测：整次阻止自动扣牌。
        if diff.has_uncertain:
            self._incomplete = True
            item = self._add_pending(_block_reason(prev, snapshot), diff.added_cards, prev, snapshot)
            return EventInference(status=UNCERTAIN, reason=item.reason, pending_id=item.pending_id, diff=diff)
        # 6) 无变化：更新基准。
        if not diff.added and not diff.removed:
            self._prev = snapshot
            self._last_timestamp = snapshot.timestamp
            return EventInference(status=NO_CHANGE, reason="已确认牌完全相同", diff=diff)
        # 7) 清桌：桌面从非空变为空，更新基准，不扣牌。
        if not diff.added and diff.removed and snapshot.total_confirmed() == 0:
            self._prev = snapshot
            self._last_timestamp = snapshot.timestamp
            return EventInference(status=TABLE_CLEARED, reason="桌面已确认牌清空，视为清桌，更新基准", diff=diff)
        # 8) 只减少牌且桌面未空：无法推断（可能漏了出牌又被清掉），不扣牌。
        if not diff.added and diff.removed:
            self._incomplete = True
            item = self._add_pending("桌面牌只减少未新增，无法可靠推断出牌，不自动扣牌", [], prev, snapshot)
            return EventInference(status=UNCERTAIN, reason=item.reason, pending_id=item.pending_id, diff=diff)
        # 9) 又增又减：可能漏了多次出牌或清桌交错，不扣牌。
        if diff.added and diff.removed:
            self._incomplete = True
            item = self._add_pending("桌面牌又增又减，可能漏了多次出牌，不自动扣牌", diff.added_cards, prev, snapshot)
            return EventInference(status=UNCERTAIN, reason=item.reason, pending_id=item.pending_id, diff=diff)
        # 10) 只新增牌：先验计数器余量，再扣牌；计数器失败则不一致。
        illegal = self._counter_can_deduct(diff.added_cards)
        if illegal is not None:
            self._incomplete = True
            item = self._add_pending(f"新增牌与计数器余量不一致：{illegal}", diff.added_cards, prev, snapshot)
            return EventInference(status=INCONSISTENT, reason=item.reason, pending_id=item.pending_id, diff=diff)
        event_id = self._next_event_id()
        counter_event = self.counter.remove_cards(diff.added_cards, source=f"tracking:{event_id}")
        if counter_event is None:
            self._incomplete = True
            item = self._add_pending("计数器扣牌失败（余量在检查后发生变化），不记事件", diff.added_cards, prev, snapshot)
            return EventInference(status=INCONSISTENT, reason=item.reason, pending_id=item.pending_id, diff=diff)
        self.deduplicator.mark_event(event_id)
        inference = EventInference(
            status=CONFIRMED,
            event_id=event_id,
            cards=list(diff.added_cards),
            counts=dict(diff.added),
            reason="只新增已确认牌，且余量足够，已扣牌",
            counter_event_id=counter_event.event_id,
            diff=diff,
        )
        self._history.append(copy.deepcopy(inference))
        self._prev = snapshot
        self._last_timestamp = snapshot.timestamp
        return inference

    # ---- 手动提交事件（带事件号去重，不经过快照）----

    def submit_event(self, event_id: str, cards: list[str]) -> EventInference:
        if self.deduplicator.is_duplicate_event(event_id):
            return EventInference(status=DUPLICATE, reason=f"事件号 {event_id} 已提交过，不重复扣牌")
        if not cards:
            return EventInference(status=INCONSISTENT, reason="提交的事件牌为空，不能扣牌")
        illegal = self._counter_can_deduct(cards)
        if illegal is not None:
            return EventInference(status=INCONSISTENT, reason=f"提交事件与计数器余量不一致：{illegal}")
        counter_event = self.counter.remove_cards(list(cards), source=f"manual-event:{event_id}")
        if counter_event is None:
            return EventInference(status=INCONSISTENT, reason="计数器扣牌失败，不记事件")
        self.deduplicator.mark_event(event_id)
        counts: dict[str, int] = {}
        for rank in cards:
            counts[rank] = counts.get(rank, 0) + 1
        inference = EventInference(
            status=CONFIRMED, event_id=event_id, cards=list(cards), counts=counts,
            reason="手动提交事件，余量足够，已扣牌", counter_event_id=counter_event.event_id,
        )
        self._history.append(copy.deepcopy(inference))
        return inference

    # ---- 人工确认复核项 ----

    def confirm_pending(self, pending_id: str) -> Optional[EventInference]:
        item = next((p for p in self._pending if p.pending_id == pending_id), None)
        if item is None:
            return None
        if not item.proposed_cards:
            return None
        illegal = self._counter_can_deduct(item.proposed_cards)
        if illegal is not None:
            return EventInference(status=INCONSISTENT, reason=f"人工确认的牌与计数器余量不一致：{illegal}", pending_id=pending_id)
        event_id = self._next_event_id()
        counter_event = self.counter.remove_cards(list(item.proposed_cards), source=f"manual-confirm:{pending_id}")
        if counter_event is None:
            return EventInference(status=INCONSISTENT, reason="计数器扣牌失败", pending_id=pending_id)
        self.deduplicator.mark_event(event_id)
        inference = EventInference(
            status=CONFIRMED, event_id=event_id, cards=list(item.proposed_cards),
            counts=dict(item.proposed_counts), reason="人工确认复核项，已扣牌",
            counter_event_id=counter_event.event_id, pending_id=pending_id,
        )
        self._history.append(copy.deepcopy(inference))
        self._pending = [p for p in self._pending if p.pending_id != pending_id]
        if item.curr_snapshot is not None:
            self._prev = item.curr_snapshot
            self._last_timestamp = item.curr_snapshot.timestamp
        self._incomplete = False
        return inference

    # ---- 撤销（与计数器同步核对）----

    def undo_last(self) -> Optional[dict]:
        if not self._history:
            return None
        last = self._history[-1]
        stack = self.counter.get_undo_stack()
        if not stack or stack[-1].event_id != last.counter_event_id:
            self._incomplete = True
            return None
        record = self.counter.undo_last()
        if record is None:
            self._incomplete = True
            return None
        self._history.pop()
        return {
            "tracker_event_id": last.event_id,
            "counter_event_id": last.counter_event_id,
            "restored_cards": list(record.restored_cards),
            "restored_counts": dict(record.restored_counts),
        }

    # ---- 重置（新一局）----

    def reset(self) -> None:
        self.counter.reset()
        self.deduplicator.reset()
        self._prev = None
        self._last_timestamp = None
        self._history = []
        self._pending = []
        self._incomplete = False
        self._event_seq = 0
        self._pending_seq = 0