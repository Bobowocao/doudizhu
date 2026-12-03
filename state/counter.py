"""记牌状态：唯一权威来源。

规则（对应用户规格 §3）：
- 每种点数剩余数量统计；已确认出牌后扣减。
- 重复截图（同一文件或解码像素哈希）不得重复扣牌。
- 低置信度识别不得直接扣牌，进入 pending 待确认。
- 支持人工修正（点数量减 1、直接设定剩余数）、手动重置。
- 保存/读取牌局记录（JSON）。

本模块不做图像识别、不做界面，只管数字。
"""
from __future__ import annotations

import json
import math
from collections import Counter
from collections.abc import Callable, Iterable
from copy import deepcopy
from dataclasses import dataclass, field, asdict
from pathlib import Path

from game_profiles.doudizhu import RANKS, initial_counts, normalize_rank

DEFAULT_CONFIDENCE_THRESHOLD = 0.60


@dataclass
class Detection:
    rank: str
    confidence: float
    bbox: list[int] | None = None

    def normalized(self) -> "Detection":
        return Detection(rank=normalize_rank(self.rank), confidence=float(self.confidence), bbox=self.bbox)


@dataclass
class ApplyResult:
    deducted: list[str] = field(default_factory=list)
    pending: list[Detection] = field(default_factory=list)
    duplicate: bool = False
    skipped_no_remaining: list[str] = field(default_factory=list)


class CardCounter:
    def __init__(self, threshold: float = DEFAULT_CONFIDENCE_THRESHOLD):
        self.threshold = float(threshold)
        self.remaining: dict[str, int] = initial_counts()
        self.seen_hashes: set[str] = set()
        self.seen_pixel_hashes: set[str] = set()
        self.history: list[dict] = []  # 每条：{source, hash, deducted, pending, manual}
        self.pending: list[dict] = []  # 待确认项：{rank, confidence, source, hash}

    # -- 查询 --
    def display_rows(self) -> list[tuple[str, int]]:
        """按固定顺序返回 (显示名, 剩余数) ——界面直接用这个顺序。"""
        from game_profiles.doudizhu import DISPLAY
        return [(DISPLAY[r], self.remaining[r]) for r in RANKS]

    def total_remaining(self) -> int:
        return sum(self.remaining.values())

    # -- 核心：应用一次识别结果 --
    def has_seen(self, image_hash: str | None = None, pixel_hash: str | None = None) -> bool:
        return bool(
            (image_hash and image_hash in self.seen_hashes)
            or (pixel_hash and pixel_hash in self.seen_pixel_hashes)
        )

    def apply(
        self, detections, source: str = "", image_hash: str | None = None, *,
        pixel_hash: str | None = None,
    ) -> ApplyResult:
        if self.has_seen(image_hash, pixel_hash):
            return ApplyResult(duplicate=True)
        result = ApplyResult()
        for det in detections:
            try:
                d = det.normalized() if isinstance(det, Detection) else Detection(
                    rank=normalize_rank(det["rank"]), confidence=float(det["confidence"]),
                    bbox=det.get("bbox"))
            except (ValueError, KeyError, TypeError):
                continue
            if not math.isfinite(d.confidence) or d.confidence < self.threshold:
                result.pending.append(d)
                self.pending.append({"rank": d.rank, "confidence": d.confidence,
                                     "source": source, "hash": image_hash})
                continue
            if self.remaining[d.rank] <= 0:
                result.skipped_no_remaining.append(d.rank)
                continue
            self.remaining[d.rank] -= 1
            result.deducted.append(d.rank)
        if image_hash:
            # 即使全是 pending，也记下哈希：同一张图重复导入不应反复
            # 把同一批 pending 追加两次；但已确认的扣牌绝不重复。
            # 注意：pending 确认扣牌时走 confirm_pending，不走 apply。
            self.seen_hashes.add(image_hash)
        if pixel_hash:
            self.seen_pixel_hashes.add(pixel_hash)
        self.history.append({"source": source, "hash": image_hash,
                             "deducted": result.deducted,
                             "pending": [asdict(p) for p in result.pending],
                             "duplicate": result.duplicate})
        return result

    def apply_table_event(self, event_id: str, cards: list[str], evidence: dict) -> ApplyResult:
        """按已确认事件整批扣牌；失败及重复均不写入状态。"""
        if any(row.get("event_id") == event_id for row in self.history):
            return ApplyResult(duplicate=True)
        ranks = [normalize_rank(card) for card in cards]
        wanted = Counter(ranks)
        exceeded = [rank for rank, count in wanted.items() if count > self.remaining[rank]]
        if not ranks or exceeded:
            return ApplyResult(skipped_no_remaining=exceeded)
        record = {
            "source": evidence["filename"], "hash": evidence["sha256"], "event_id": event_id,
            "deducted": ranks, "pending": [], "manual": "table_event", "evidence": deepcopy(evidence),
        }
        for rank, count in wanted.items():
            self.remaining[rank] -= count
        self.history.append(record)
        return ApplyResult(deducted=list(ranks))

    def confirm_pending(self, index: int) -> bool:
        """人工确认一条 pending，确认后才扣牌。越界返回 False。"""
        if index < 0 or index >= len(self.pending):
            return False
        item = self.pending.pop(index)
        rank = item["rank"]
        if self.remaining[rank] <= 0:
            return False
        self.remaining[rank] -= 1
        self.history.append({"source": item.get("source", ""), "hash": item.get("hash"),
                             "deducted": [rank], "pending": [], "manual": "confirm_pending"})
        return True

    def discard_pending(self, index: int) -> bool:
        if index < 0 or index >= len(self.pending):
            return False
        self.pending.pop(index)
        return True

    # -- 人工修正 --
    def click_decrement(self, rank: str) -> bool:
        """界面点数量减 1；已为 0 时不减，返回 False。"""
        r = normalize_rank(rank)
        if self.remaining[r] <= 0:
            return False
        self.remaining[r] -= 1
        self.history.append({"source": "manual_click", "hash": None,
                             "deducted": [r], "pending": [], "manual": "click"})
        return True

    def set_remaining(self, rank: str, count: int) -> None:
        r = normalize_rank(rank)
        if count < 0:
            raise ValueError("剩余数不能为负")
        from game_profiles.doudizhu import INITIAL_COUNTS
        if count > INITIAL_COUNTS[r]:
            raise ValueError(f"{r} 初始只有 {INITIAL_COUNTS[r]} 张")
        prev = self.remaining[r]
        self.remaining[r] = int(count)
        self.history.append({"source": "manual_set", "hash": None,
                             "deducted": [], "pending": [], "manual": f"set {r}={count}",
                             "rank": r, "previous": prev})

    def click_increment(self, rank: str) -> bool:
        """界面右键加 1；已达初始上限时不增，返回 False。"""
        r = normalize_rank(rank)
        from game_profiles.doudizhu import INITIAL_COUNTS
        if self.remaining[r] >= INITIAL_COUNTS[r]:
            return False
        self.remaining[r] += 1
        self.history.append({"source": "manual_right_click", "hash": None,
                             "deducted": [], "added": [r], "pending": [],
                             "manual": "right_click_increment"})
        return True

    def undo_last_manual(self) -> dict | None:
        """仅撤销最近一条可逆手动计数调整（点击减1、右键加1、人工设定）；不碰已确认事件与重置。"""
        if not self.history:
            return None
        last = self.history[-1]
        manual = last.get("manual")
        if manual == "click" and len(last.get("deducted", [])) == 1:
            rank = normalize_rank(last["deducted"][0])
            self.history.pop()
            self.remaining[rank] += 1
            return last
        if manual == "right_click_increment" and len(last.get("added", [])) == 1:
            rank = normalize_rank(last["added"][0])
            self.history.pop()
            self.remaining[rank] -= 1
            return last
        if isinstance(manual, str) and manual.startswith("set ") and "rank" in last and "previous" in last:
            rank = normalize_rank(last["rank"])
            prev = int(last["previous"])
            self.history.pop()
            self.remaining[rank] = prev
            return last
        return None

    def bomb_candidates(self) -> list[str]:
        """返回仍完整未出（剩余 4 张）的非王点数列表，按牌面顺序排列。"""
        return [r for r in RANKS if r not in ("BJ", "SJ") and self.remaining[r] == 4]

    def has_rocket(self) -> bool:
        """返回大小王是否均尚未出（剩余各 1 张）。"""
        return self.remaining["BJ"] == 1 and self.remaining["SJ"] == 1

    def reset(self) -> None:
        """手动重置：恢复 54 张、清空去重集合与待确认，历史留一条 reset 记录后清空。"""
        self.remaining = initial_counts()
        self.seen_hashes = set()
        self.seen_pixel_hashes = set()
        self.pending = []
        self.history = [{"source": "reset", "hash": None, "deducted": [],
                         "pending": [], "manual": "reset"}]

    # -- 持久化 --
    def to_dict(self) -> dict:
        return {"remaining": self.remaining, "seen_hashes": sorted(self.seen_hashes),
                "seen_pixel_hashes": sorted(self.seen_pixel_hashes),
                "history": self.history, "pending": self.pending, "threshold": self.threshold}

    def save(self, path: str | Path) -> Path:
        p = Path(path)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(json.dumps(self.to_dict(), ensure_ascii=False, indent=2), encoding="utf-8")
        return p

    @classmethod
    def load(
        cls, path: str | Path, *,
        recover_pixel_hashes: Callable[[set[str]], Iterable[str]] | None = None,
    ) -> "CardCounter":
        """旧存档可用当前归档的校验结果补齐像素身份。"""
        data = json.loads(Path(path).read_text(encoding="utf-8"))
        return cls.from_dict(data, recover_pixel_hashes=recover_pixel_hashes)

    @classmethod
    def from_dict(
        cls, data: dict, *,
        recover_pixel_hashes: Callable[[set[str]], Iterable[str]] | None = None,
    ) -> "CardCounter":
        obj = cls(threshold=data.get("threshold", DEFAULT_CONFIDENCE_THRESHOLD))
        obj.remaining = {**initial_counts(), **{normalize_rank(k): int(v) for k, v in data.get("remaining", {}).items()}}
        obj.seen_hashes = set(data.get("seen_hashes", []))
        obj.seen_pixel_hashes = set(data.get("seen_pixel_hashes", []))
        if recover_pixel_hashes is not None:
            obj.seen_pixel_hashes.update(recover_pixel_hashes(obj.seen_hashes.copy()))
        obj.history = data.get("history", [])
        obj.pending = data.get("pending", [])
        return obj
