"""Task 6 快照比较（说明书 §9.3：比较相邻快照）。

只比较已确认牌的多重集（点数 → 张数），不比较位置：
- added：新快照里比旧快照多出来的牌（按张数差，不是按列表差）；
- removed：旧快照里有、新快照里少了的牌；
- unchanged：两边都有的牌（取较小张数）。
不确定牌不进比较集合，但 has_uncertain 会置真，调用方
（event_detector）据此整次阻止自动推断——哪怕其中
有已确认牌，也不做部分自动扣牌。

P0-A：任意一侧是“不完整观测”（有候选被丢弃）也置 has_uncertain，
并把不完整信息写进 incomplete_details，序列化后能查明是哪张
快照不完整、丢弃了多少候选、候选框和原因。
丢弃候选绝不进入 added / removed / unchanged，不猜它是什么牌。
"""
from __future__ import annotations

from collections import Counter
from dataclasses import dataclass, field

from tracking.snapshot import Snapshot


@dataclass
class SnapshotDiff:
    prev_snapshot_id: str
    curr_snapshot_id: str
    added: dict[str, int] = field(default_factory=dict)
    removed: dict[str, int] = field(default_factory=dict)
    unchanged: dict[str, int] = field(default_factory=dict)
    has_uncertain: bool = False
    uncertain_details: list[dict] = field(default_factory=list)
    incomplete_details: list[dict] = field(default_factory=list)

    @property
    def added_cards(self) -> list[str]:
        cards: list[str] = []
        for rank, count in self.added.items():
            cards.extend([rank] * count)
        return cards

    @property
    def removed_cards(self) -> list[str]:
        cards: list[str] = []
        for rank, count in self.removed.items():
            cards.extend([rank] * count)
        return cards

    def to_dict(self) -> dict:
        return {
            "prev_snapshot_id": self.prev_snapshot_id,
            "curr_snapshot_id": self.curr_snapshot_id,
            "added": dict(self.added),
            "removed": dict(self.removed),
            "unchanged": dict(self.unchanged),
            "added_cards": self.added_cards,
            "removed_cards": self.removed_cards,
            "has_uncertain": self.has_uncertain,
            "uncertain_details": list(self.uncertain_details),
            "incomplete_details": list(self.incomplete_details),
        }


def compare_snapshots(prev: Snapshot, curr: Snapshot) -> SnapshotDiff:
    if prev is None or curr is None:
        raise ValueError("比较快照需要前后两张快照，单张快照不能比较")
    prev_counts = Counter(prev.confirmed_counts())
    curr_counts = Counter(curr.confirmed_counts())
    added = {r: c for r, c in (curr_counts - prev_counts).items() if c > 0}
    removed = {r: c for r, c in (prev_counts - curr_counts).items() if c > 0}
    unchanged = {r: min(prev_counts[r], curr_counts[r]) for r in set(prev_counts) | set(curr_counts) if min(prev_counts[r], curr_counts[r]) > 0}
    uncertain_details = []
    incomplete_details = []
    for snap in (prev, curr):
        for r in snap.uncertain_results():
            uncertain_details.append({
                "snapshot_id": snap.snapshot_id,
                "rank": r.rank.value if r.rank else None,
                "confidence": r.confidence,
                "status": r.status,
            })
        if snap.has_dropped_candidates:
            incomplete_details.append({
                "snapshot_id": snap.snapshot_id,
                "observation_complete": snap.observation_complete,
                "boxes_dropped": snap.boxes_dropped,
                "dropped_candidates": [dict(d) for d in snap.dropped_candidates],
            })
    return SnapshotDiff(
        prev_snapshot_id=prev.snapshot_id,
        curr_snapshot_id=curr.snapshot_id,
        added=added,
        removed=removed,
        unchanged=unchanged,
        has_uncertain=prev.has_uncertain() or curr.has_uncertain(),
        uncertain_details=uncertain_details,
        incomplete_details=incomplete_details,
    )