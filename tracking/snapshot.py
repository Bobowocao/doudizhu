"""Task 6 截图快照（说明书 §9.1）。

快照 ≠ 出牌事件：快照只记录“某张截图里识别到了什么”，
出牌事件必须比较前后两张快照后才能推断（见 comparator /
event_detector），单张快照永远不直接扣牌。

- confirmed：状态为 CONFIRMED 的牌，才是可用于比较的可靠牌；
  REVIEW / FAILED 的牌一律算不确定牌，只进复核，不进比较的
  可靠集合（比较时 has_uncertain 会置真，见 comparator）。
- image_hash：文件 SHA-256（Task 4 loader / tracking/dedup），
  用于精确去重；不同文件即使画面相同，哈希也不同，不算重复。
- timestamp：截图时间（秒，float）或 None；None 时不做时间
  顺序判断，只按导入顺序比较。
- snapshot_id：每次 make_snapshot 生成唯一号，与哈希无关；
  重复判断靠哈希，不靠这个号。

P0-A 不完整观测：
- boxes_dropped / dropped_candidates：来自管线（分类失败被丢弃
  的候选框与原因）。只要有已知候选被丢弃，整张快照就是“不完整
  观测”（observation_complete == False），即使其余结果都是有限
  置信度的 CONFIRMED，也不得参与自动扣牌。
- has_uncertain() 会把“不完整观测”也算作不确定，整次阻断。
- 旧的“仅结果列表”入口（make_snapshot / 直接构造 Snapshot 不传
  丢弃信息）无法自行恢复被上游删除的信息，默认视为完整观测，不
  无理由把旧快照都改判为不完整。
"""
from __future__ import annotations

import math
import uuid
from collections import Counter
from dataclasses import dataclass, field
from typing import Optional

from models.card import Rank
from models.recognition import RecognitionResult


@dataclass(frozen=True)
class Snapshot:
    snapshot_id: str
    image_hash: str
    results: tuple[RecognitionResult, ...] = ()
    timestamp: Optional[float] = None
    boxes_dropped: int = 0
    dropped_candidates: tuple[dict, ...] = ()

    @staticmethod
    def _is_reliable_confirmed(r: RecognitionResult) -> bool:
        return (
            r.status == "CONFIRMED"
            and r.rank is not None
            and math.isfinite(float(r.confidence))
        )

    @property
    def has_dropped_candidates(self) -> bool:
        return self.boxes_dropped > 0 or bool(self.dropped_candidates)

    @property
    def observation_complete(self) -> bool:
        return not self.has_dropped_candidates

    def confirmed_counts(self) -> dict[str, int]:
        counts: Counter[str] = Counter()
        for r in self.results:
            if self._is_reliable_confirmed(r):
                counts[r.rank.value] += 1
        return dict(counts)

    def confirmed_cards(self) -> list[str]:
        return [r.rank.value for r in self.results if self._is_reliable_confirmed(r)]

    def uncertain_results(self) -> list[RecognitionResult]:
        return [r for r in self.results if not self._is_reliable_confirmed(r)]

    def has_uncertain(self) -> bool:
        return self.has_dropped_candidates or any(
            not self._is_reliable_confirmed(r) for r in self.results
        )

    def total_confirmed(self) -> int:
        return sum(self.confirmed_counts().values())

    def to_dict(self) -> dict:
        return {
            "snapshot_id": self.snapshot_id,
            "image_hash": self.image_hash,
            "timestamp": self.timestamp,
            "boxes_dropped": self.boxes_dropped,
            "dropped_candidates": [dict(d) for d in self.dropped_candidates],
            "observation_complete": self.observation_complete,
            "confirmed_counts": self.confirmed_counts(),
            "uncertain": [
                {"rank": r.rank.value if r.rank else None, "confidence": r.confidence, "status": r.status}
                for r in self.uncertain_results()
            ],
            "results": [
                {
                    "rank": r.rank.value if r.rank else None,
                    "confidence": r.confidence,
                    "bbox": list(r.bbox),
                    "status": r.status,
                }
                for r in self.results
            ],
        }


def _normalize_dropped_candidates(dropped_candidates) -> tuple[dict, ...]:
    """把传入的丢弃候选证据规范化成 (dict, ...)，只保留 dict 项。"""
    if not dropped_candidates:
        return ()
    return tuple(dict(c) for c in dropped_candidates if isinstance(c, dict))


def make_snapshot(
    results: list[RecognitionResult],
    image_hash: str,
    timestamp: Optional[float] = None,
    *,
    boxes_dropped: int = 0,
    dropped_candidates: Optional[list[dict]] = None,
) -> Snapshot:
    return Snapshot(
        snapshot_id=f"snap-{uuid.uuid4().hex[:12]}",
        image_hash=image_hash,
        results=tuple(results),
        timestamp=timestamp,
        boxes_dropped=int(boxes_dropped or 0),
        dropped_candidates=_normalize_dropped_candidates(dropped_candidates),
    )


def _extract_dropped_candidates(pipeline_result) -> tuple[dict, ...]:
    """从管线结果里取被丢弃候选的证据。

    优先用管线独立的 dropped_candidates 元数据；若没有（例如
    测试里用 SimpleNamespace 只给了 debug），则从 debug 里筛
    dropped 为真的条目，不编造点数或置信度。
    """
    explicit = getattr(pipeline_result, "dropped_candidates", None)
    if explicit:
        return tuple(dict(c) for c in explicit if isinstance(c, dict))
    debug = getattr(pipeline_result, "debug", None)
    if debug:
        return tuple(
            dict(d) for d in debug if isinstance(d, dict) and d.get("dropped")
        )
    return ()


def make_snapshot_from_pipeline(pipeline_result, image_hash: str, timestamp: Optional[float] = None) -> Snapshot:
    """从 Task 5 管线结果建快照；管线结果原样进快照，不改状态、不扣牌。

    同时把管线记录的丢弃候选数量与证据带进快照（P0-A），
    有候选被丢弃的整张快照即为不完整观测，自动扣牌前会阻断。
    """
    return make_snapshot(
        list(pipeline_result.results),
        image_hash,
        timestamp=timestamp,
        boxes_dropped=int(getattr(pipeline_result, "boxes_dropped", 0) or 0),
        dropped_candidates=list(_extract_dropped_candidates(pipeline_result)),
    )


def make_snapshot_from_cards(
    cards: list[tuple[str, str]],
    image_hash: str,
    timestamp: Optional[float] = None,
) -> Snapshot:
    """合成测试用：按 (点数值, 状态) 建快照，点数值如 大王/A/10。

    只用于状态跟踪逻辑测试，不代表真实识别结果。
    """
    results = []
    for rank_value, status in cards:
        rank = Rank(rank_value)
        results.append(RecognitionResult(rank=rank, confidence=1.0 if status == "CONFIRMED" else 0.5, bbox=[], status=status))
    return make_snapshot(results, image_hash, timestamp=timestamp)