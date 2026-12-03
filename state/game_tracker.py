"""Five-view stateful card tracker and anomaly guard for classic 3-player Dou Dizhu.

Separates five distinct counting views without double-counting kitty or self hand:
1. known_hand: cards currently held by "self" (not yet played)
2. public_kitty: the 3 revealed bottom cards (reference record; never blindly added to unknown)
3. played_cards: confirmed cards played by all 3 players so far
4. unplayed_total: initial_54 - played_cards (all cards not yet played on table)
5. unknown_outside_hand: unplayed_total - known_hand (opponent-held + unplayed unknown cards)

Protections:
- Low confidence (< threshold) or NaN/Inf never mutates state.
- Duplicate event_id with identical payload is idempotent; mismatch is flagged as conflict.
- Cross-round events are rejected.
- Negative counts, >4 regular cards, >1 joker, or opponent playing self-held cards are rejected.
"""
from __future__ import annotations

from collections import Counter
from copy import deepcopy
from dataclasses import dataclass, field
from enum import Enum
import math
from typing import Iterable

from game_profiles.doudizhu import DISPLAY, INITIAL_COUNTS, RANKS, TOTAL_CARDS, initial_counts, normalize_rank
from rules.doudizhu_rules import HandPlay, classify_hand, validate_play_turn

VERSION = "game-tracker-v1"
DEFAULT_CONFIDENCE_THRESHOLD = 0.60


class GamePhase(str, Enum):
    WAITING = "waiting"
    DEALING = "dealing"
    PLAYING = "playing"
    SETTLEMENT = "settlement"


@dataclass(frozen=True)
class TrackerDecision:
    status: str
    reason: str
    event_id: str | None = None
    hand_play: HandPlay | None = None


@dataclass(frozen=True)
class PlayEventRecord:
    event_id: str
    player: str
    action: str  # "play" | "pass"
    cards: tuple[str, ...]
    hand_type: str | None
    confidence: float | None
    source: str
    frame_id: str | None = None

    def to_dict(self) -> dict:
        return {
            "event_id": self.event_id,
            "player": self.player,
            "action": self.action,
            "cards": list(self.cards),
            "hand_type": self.hand_type,
            "confidence": self.confidence,
            "source": self.source,
            "frame_id": self.frame_id,
        }


def _zero_counts() -> dict[str, int]:
    return {rank: 0 for rank in RANKS}


def _dict_from_counter(counter: Counter[str]) -> dict[str, int]:
    return {rank: int(counter.get(rank, 0)) for rank in RANKS}


def _normalize_cards(cards: Iterable[str]) -> tuple[str, ...]:
    if isinstance(cards, (str, bytes)):
        raise ValueError("cards 必须是可迭代牌面列表，不能是单个字符串")
    return tuple(normalize_rank(c) for c in cards)


class GameTracker:
    """Authoritative 5-view state engine for classic 3-player Dou Dizhu."""

    def __init__(
        self,
        round_id: str,
        *,
        confidence_threshold: float = DEFAULT_CONFIDENCE_THRESHOLD,
        validate_rules: bool = True,
    ) -> None:
        if not isinstance(round_id, str) or not round_id.strip():
            raise ValueError("round_id 不能为空")
        if not math.isfinite(confidence_threshold) or not 0.0 < confidence_threshold <= 1.0:
            raise ValueError("confidence_threshold 必须在 (0, 1] 内")
        self.round_id = round_id.strip()
        self.confidence_threshold = float(confidence_threshold)
        self.validate_rules = bool(validate_rules)

        self.phase: GamePhase = GamePhase.WAITING
        self.landlord: str | None = None
        self.winner: str | None = None

        self._known_hand: dict[str, int] = _zero_counts()
        self._has_self_hand: bool = False
        self._public_kitty: list[str] = []
        self._kitty_merged: bool = False
        self._played: dict[str, int] = _zero_counts()

        self._active_play: HandPlay | None = None
        self._active_player: str | None = None
        self._consecutive_passes: int = 0

        self._events: list[PlayEventRecord] = []
        self._event_index: dict[str, PlayEventRecord] = {}
        self._frame_to_event: dict[str, str] = {}
        self._anomalies: list[dict] = []

    def _log_anomaly(self, kind: str, detail: str, *, event_id: str | None = None) -> None:
        self._anomalies.append({
            "kind": kind,
            "detail": detail,
            "event_id": event_id,
            "round_id": self.round_id,
        })

    # -- Setup & Views --

    def set_self_hand(self, cards: Iterable[str]) -> None:
        normalized = _normalize_cards(cards)
        wanted = Counter(normalized)
        unplayed = self.unplayed_total()
        if sum(wanted.values()) > 20:
            raise ValueError("单名玩家手牌总数不能超过 20 张")
        for rank, count in wanted.items():
            if count > unplayed[rank]:
                raise ValueError(f"{rank} 数量 {count} 超过当前未出上限 {unplayed[rank]}")
        self._known_hand = _dict_from_counter(wanted)
        self._has_self_hand = True
        if self.phase == GamePhase.WAITING:
            self.phase = GamePhase.DEALING

    def set_public_kitty(
        self,
        cards: Iterable[str],
        *,
        landlord: str,
        merge_into_self_hand: bool = False,
    ) -> None:
        if landlord not in ("self", "left", "right"):
            raise ValueError(f"非法地主座位: {landlord!r}")
        normalized = list(_normalize_cards(cards))
        if len(normalized) != 3:
            raise ValueError("经典斗地主底牌必须为 3 张")

        kitty_counts = Counter(normalized)
        unplayed = self.unplayed_total()
        for rank, count in kitty_counts.items():
            if count > INITIAL_COUNTS[rank]:
                raise ValueError(f"底牌中 {rank} 数量非法")

        if landlord == "self":
            if merge_into_self_hand:
                if not self._kitty_merged:
                    if sum(self._known_hand.values()) + 3 > 20:
                        raise ValueError("合并底牌后己方手牌超过 20 张")
                    for rank, count in kitty_counts.items():
                        if self._known_hand[rank] + count > unplayed[rank]:
                            raise ValueError(f"合并底牌导致 {rank} 超出未出总数")
                    for rank, count in kitty_counts.items():
                        self._known_hand[rank] += count
                    self._kitty_merged = True
                    self._has_self_hand = True
            else:
                if self._has_self_hand and not self._events:
                    for rank, count in kitty_counts.items():
                        if self._known_hand[rank] < count:
                            raise ValueError("己方为地主且未要求合并底牌，但已知手牌未包含公开底牌")
        else:
            if self._has_self_hand and not self._events:
                for rank, count in kitty_counts.items():
                    if self._known_hand[rank] + count > unplayed[rank]:
                        raise ValueError(f"对手底牌 {rank} 与己方手牌合计超过 54 张上限")

        self.landlord = landlord
        self._public_kitty = normalized
        if self.phase in (GamePhase.WAITING, GamePhase.DEALING):
            self.phase = GamePhase.PLAYING

    def known_hand(self) -> dict[str, int]:
        return dict(self._known_hand)

    def public_kitty(self) -> list[str]:
        return list(self._public_kitty)

    def played_cards(self) -> dict[str, int]:
        return dict(self._played)

    def unplayed_total(self) -> dict[str, int]:
        return {rank: INITIAL_COUNTS[rank] - self._played[rank] for rank in RANKS}

    def unknown_outside_hand(self) -> dict[str, int]:
        unplayed = self.unplayed_total()
        return {rank: unplayed[rank] - self._known_hand[rank] for rank in RANKS}

    def get_views(self) -> dict:
        """Return all 5 strictly separated card views and total invariants."""
        unplayed = self.unplayed_total()
        unknown = self.unknown_outside_hand()
        return {
            "round_id": self.round_id,
            "phase": self.phase.value,
            "landlord": self.landlord,
            "winner": self.winner,
            "known_hand": self.known_hand(),
            "public_kitty": self.public_kitty(),
            "played_cards": self.played_cards(),
            "unplayed_total": unplayed,
            "unknown_outside_hand": unknown,
            "totals": {
                "deck": TOTAL_CARDS,
                "known_hand": sum(self._known_hand.values()),
                "played_cards": sum(self._played.values()),
                "unplayed_total": sum(unplayed.values()),
                "unknown_outside_hand": sum(unknown.values()),
            },
        }

    def anomalies(self) -> list[dict]:
        return deepcopy(self._anomalies)

    def events(self) -> list[dict]:
        return [e.to_dict() for e in self._events]

    # -- Event Processing --

    def record_play_event(
        self,
        event_id: str,
        player: str,
        cards: Iterable[str],
        *,
        round_id: str | None = None,
        confidence: float | None = None,
        source: str = "",
        frame_id: str | None = None,
    ) -> TrackerDecision:
        if not isinstance(event_id, str) or not event_id.strip():
            self._log_anomaly("invalid_event_id", "event_id 为空")
            return TrackerDecision("REJECTED", "event_id 不能为空")

        if round_id is not None and round_id != self.round_id:
            self._log_anomaly("round_mismatch", f"事件牌局 {round_id} 与当前 {self.round_id} 不符", event_id=event_id)
            return TrackerDecision("ROUND_MISMATCH", "禁止跨牌局混入事件", event_id=event_id)

        if self.winner is not None:
            self._log_anomaly("game_already_settled", "牌局已结束", event_id=event_id)
            return TrackerDecision("REJECTED", "牌局已结算，请重置开启新一局", event_id=event_id)

        if confidence is not None:
            if not isinstance(confidence, (int, float)) or isinstance(confidence, bool) or not math.isfinite(confidence):
                self._log_anomaly("invalid_confidence", f"非法置信度 {confidence!r}", event_id=event_id)
                return TrackerDecision("LOW_CONFIDENCE_REJECTED", "置信度非法（NaN/Inf），拒绝扣牌", event_id=event_id)
            if confidence < self.confidence_threshold:
                self._log_anomaly("low_confidence", f"置信度 {confidence:.3f} < {self.confidence_threshold:.2f}", event_id=event_id)
                return TrackerDecision("LOW_CONFIDENCE_REJECTED", "低置信度识别不得自动扣牌，需人工确认", event_id=event_id)

        try:
            normalized = _normalize_cards(cards)
        except (ValueError, TypeError) as exc:
            self._log_anomaly("invalid_cards", str(exc), event_id=event_id)
            return TrackerDecision("INVALID_CARDS", str(exc), event_id=event_id)

        if not normalized:
            self._log_anomaly("empty_play", "出牌事件缺少牌面", event_id=event_id)
            return TrackerDecision("INVALID_HAND", "出牌不能为空；过牌请调用 record_pass_event", event_id=event_id)

        canonical_cards = tuple(sorted(normalized))

        if event_id in self._event_index:
            existing = self._event_index[event_id]
            if existing.action == "play" and existing.player == player and tuple(sorted(existing.cards)) == canonical_cards:
                return TrackerDecision("DUPLICATE_IGNORED", "同一出牌事件已确认，幂等忽略", event_id=event_id)
            self._log_anomaly("event_conflict", f"event_id={event_id} 内容冲突", event_id=event_id)
            return TrackerDecision("CONFLICT_REJECTED", "同一事件编号内容冲突，已阻断", event_id=event_id)

        if frame_id is not None and frame_id in self._frame_to_event:
            bound_event_id = self._frame_to_event[frame_id]
            if bound_event_id != event_id:
                self._log_anomaly("frame_conflict", f"frame_id={frame_id} 已绑定到 {bound_event_id}", event_id=event_id)
                return TrackerDecision("CONFLICT_REJECTED", "同一帧已被绑定到其他事件", event_id=event_id)

        hand_play: HandPlay | None = None
        if self.validate_rules:
            ok, reason, hand_play = validate_play_turn(self._active_play, self._active_player, player, normalized)
            if not ok or hand_play is None:
                self._log_anomaly("rule_violation", reason, event_id=event_id)
                status = "CANNOT_BEAT" if "压不过" in reason else "INVALID_HAND"
                return TrackerDecision(status, reason, event_id=event_id)
        else:
            if player not in ("self", "left", "right"):
                return TrackerDecision("REJECTED", f"非法玩家座位: {player!r}", event_id=event_id)
            hand_play = classify_hand(normalized)

        wanted = Counter(normalized)
        unplayed = self.unplayed_total()
        unknown = self.unknown_outside_hand()

        for rank, count in wanted.items():
            if count > unplayed[rank]:
                self._log_anomaly("exceeds_unplayed", f"{rank} 出牌 {count} > 未出 {unplayed[rank]}", event_id=event_id)
                return TrackerDecision("EXCEEDS_REMAINING", f"{rank} 剩余总牌不足", event_id=event_id)

        if player == "self":
            if self._has_self_hand:
                for rank, count in wanted.items():
                    if count > self._known_hand[rank]:
                        self._log_anomaly("exceeds_self_hand", f"己方出 {rank}*{count} 超过已知手牌 {self._known_hand[rank]}", event_id=event_id)
                        return TrackerDecision("EXCEEDS_SELF_HAND", f"己方已知手牌中 {rank} 不足", event_id=event_id)
        else:
            for rank, count in wanted.items():
                if count > unknown[rank]:
                    self._log_anomaly("exceeds_unknown", f"对手出 {rank}*{count} 超过外界未知牌 {unknown[rank]}", event_id=event_id)
                    return TrackerDecision("CONFLICT_WITH_SELF_HAND", f"对手不可能打出仅剩在己方手牌中的 {rank}", event_id=event_id)

        # Atomic state commit
        for rank, count in wanted.items():
            self._played[rank] += count
            if player == "self" and self._has_self_hand:
                self._known_hand[rank] -= count

        self.phase = GamePhase.PLAYING
        self._active_play = hand_play
        self._active_player = player
        self._consecutive_passes = 0

        stored_cards = hand_play.cards if hand_play is not None else tuple(normalized)
        record = PlayEventRecord(
            event_id=event_id,
            player=player,
            action="play",
            cards=stored_cards,
            hand_type=hand_play.hand_type.value if hand_play is not None else None,
            confidence=confidence,
            source=source,
            frame_id=frame_id,
        )
        self._events.append(record)
        self._event_index[event_id] = record
        if frame_id is not None:
            self._frame_to_event[frame_id] = event_id

        if player == "self" and self._has_self_hand and sum(self._known_hand.values()) == 0:
            self.winner = "self"
            self.phase = GamePhase.SETTLEMENT

        return TrackerDecision("CONFIRMED", "出牌事件已确认并更新五口径统计", event_id=event_id, hand_play=hand_play)

    def record_pass_event(
        self,
        event_id: str,
        player: str,
        *,
        round_id: str | None = None,
        source: str = "",
        frame_id: str | None = None,
    ) -> TrackerDecision:
        if not isinstance(event_id, str) or not event_id.strip():
            return TrackerDecision("REJECTED", "event_id 不能为空")
        if round_id is not None and round_id != self.round_id:
            self._log_anomaly("round_mismatch", f"过牌事件牌局 {round_id} 与当前 {self.round_id} 不符", event_id=event_id)
            return TrackerDecision("ROUND_MISMATCH", "禁止跨牌局混入事件", event_id=event_id)
        if player not in ("self", "left", "right"):
            return TrackerDecision("REJECTED", f"非法玩家座位: {player!r}", event_id=event_id)

        if event_id in self._event_index:
            existing = self._event_index[event_id]
            if existing.action == "pass" and existing.player == player:
                return TrackerDecision("DUPLICATE_IGNORED", "同一过牌事件已记录，幂等忽略", event_id=event_id)
            self._log_anomaly("event_conflict", f"event_id={event_id} 过牌冲突", event_id=event_id)
            return TrackerDecision("CONFLICT_REJECTED", "同一事件编号内容冲突", event_id=event_id)

        if self._active_play is None or self._active_player == player:
            self._log_anomaly("illegal_lead_pass", f"{player} 拥有领出权时过牌", event_id=event_id)
            return TrackerDecision("INVALID_PASS", "当前拥有领出权，不能过牌", event_id=event_id)

        self._consecutive_passes += 1
        if self._consecutive_passes >= 2:
            self._active_play = None
            self._active_player = None
            self._consecutive_passes = 0

        record = PlayEventRecord(
            event_id=event_id,
            player=player,
            action="pass",
            cards=(),
            hand_type=None,
            confidence=None,
            source=source,
            frame_id=frame_id,
        )
        self._events.append(record)
        self._event_index[event_id] = record
        if frame_id is not None:
            self._frame_to_event[frame_id] = event_id
        return TrackerDecision("PASS_CONFIRMED", "过牌已记录", event_id=event_id)

    def mark_settlement(self, winner: str) -> None:
        if winner not in ("self", "left", "right"):
            raise ValueError(f"非法胜者座位: {winner!r}")
        self.winner = winner
        self.phase = GamePhase.SETTLEMENT

    def manual_adjust_played(self, rank: str, delta: int, reason: str = "") -> None:
        """Bounded manual correction of played count without violating deck invariants."""
        r = normalize_rank(rank)
        new_played = self._played[r] + int(delta)
        if not 0 <= new_played <= INITIAL_COUNTS[r]:
            raise ValueError(f"修正后 {r} 已出数 {new_played} 超出 [0, {INITIAL_COUNTS[r]}]")
        if self._has_self_hand and self._known_hand[r] > INITIAL_COUNTS[r] - new_played:
            raise ValueError(f"修正后 {r} 未出数少于己方已知手牌")
        self._played[r] = new_played
        self._log_anomaly("manual_correction", f"{r} delta={delta:+d} reason={reason}")

    def reset(self, new_round_id: str) -> None:
        if not isinstance(new_round_id, str) or not new_round_id.strip():
            raise ValueError("新牌局 round_id 不能为空")
        self.__init__(
            new_round_id,
            confidence_threshold=self.confidence_threshold,
            validate_rules=self.validate_rules,
        )

    # -- PiP Display Payload & Persistence --

    def to_pip_payload(self, mode: str = "unknown_outside_hand") -> dict:
        """Build 2x15 PiP display payload (7:1 target layout) with explicit view label."""
        if mode == "unknown_outside_hand":
            counts = self.unknown_outside_hand()
        elif mode == "unplayed_total":
            counts = self.unplayed_total()
        else:
            raise ValueError("mode 仅支持 unknown_outside_hand 或 unplayed_total")

        columns = []
        for rank in RANKS:
            n = counts[rank]
            tier = "green" if n >= 4 else ("gold" if n in (2, 3) else ("red" if n == 1 else "gray"))
            columns.append({"rank": rank, "display": DISPLAY[rank], "count": n, "color_tier": tier})
        bombs = [r for r in RANKS if r not in ("BJ", "SJ") and counts[r] == 4]
        rocket = counts["BJ"] == 1 and counts["SJ"] == 1
        return {
            "version": VERSION,
            "round_id": self.round_id,
            "phase": self.phase.value,
            "mode": mode,
            "target_aspect": "7:1",
            "total_count": sum(counts.values()),
            "columns": columns,
            "bomb_candidates": bombs,
            "rocket_available": rocket,
        }

    def to_dict(self) -> dict:
        return {
            "format": VERSION,
            "round_id": self.round_id,
            "confidence_threshold": self.confidence_threshold,
            "validate_rules": self.validate_rules,
            "phase": self.phase.value,
            "landlord": self.landlord,
            "winner": self.winner,
            "known_hand": dict(self._known_hand),
            "has_self_hand": self._has_self_hand,
            "public_kitty": list(self._public_kitty),
            "kitty_merged": self._kitty_merged,
            "played": dict(self._played),
            "active_play": self._active_play.to_dict() if self._active_play is not None else None,
            "active_player": self._active_player,
            "consecutive_passes": self._consecutive_passes,
            "events": [e.to_dict() for e in self._events],
            "anomalies": deepcopy(self._anomalies),
        }

    @classmethod
    def from_dict(cls, data: dict) -> "GameTracker":
        if data.get("format") != VERSION:
            raise ValueError("不支持的 GameTracker 快照版本")
        tracker = cls(
            data["round_id"],
            confidence_threshold=float(data.get("confidence_threshold", DEFAULT_CONFIDENCE_THRESHOLD)),
            validate_rules=bool(data.get("validate_rules", True)),
        )
        tracker.phase = GamePhase(data["phase"])
        tracker.landlord = data.get("landlord")
        tracker.winner = data.get("winner")
        tracker._has_self_hand = bool(data.get("has_self_hand", False))
        tracker._public_kitty = [normalize_rank(r) for r in data.get("public_kitty", [])]
        tracker._kitty_merged = bool(data.get("kitty_merged", False))
        tracker._active_player = data.get("active_player")
        tracker._consecutive_passes = int(data.get("consecutive_passes", 0))

        known = {rank: int(data["known_hand"][rank]) for rank in RANKS}
        played = {rank: int(data["played"][rank]) for rank in RANKS}
        for rank in RANKS:
            if not 0 <= played[rank] <= INITIAL_COUNTS[rank]:
                raise ValueError(f"已出牌 {rank} 超出合法范围")
            if not 0 <= known[rank] <= INITIAL_COUNTS[rank] - played[rank]:
                raise ValueError(f"已知手牌 {rank} 超出未出牌上限")
        tracker._known_hand = known
        tracker._played = played

        active = data.get("active_play")
        if active is not None:
            tracker._active_play = classify_hand(active["cards"])

        for row in data.get("events", []):
            rec = PlayEventRecord(
                event_id=row["event_id"],
                player=row["player"],
                action=row["action"],
                cards=tuple(row["cards"]),
                hand_type=row.get("hand_type"),
                confidence=row.get("confidence"),
                source=row.get("source", ""),
                frame_id=row.get("frame_id"),
            )
            tracker._events.append(rec)
            tracker._event_index[rec.event_id] = rec
            if rec.frame_id is not None:
                tracker._frame_to_event[rec.frame_id] = rec.event_id
        tracker._anomalies = deepcopy(data.get("anomalies", []))
        return tracker
