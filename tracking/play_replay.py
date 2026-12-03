"""离线逐帧回放。只接受已有明确牌局、座位和回合证据的人工确认。"""
from __future__ import annotations

import json
from collections.abc import Callable
from dataclasses import dataclass
from typing import Literal

from game_profiles.doudizhu import normalize_rank
from models.card import Rank
from tracking.event_detector import CONFIRMED, DUPLICATE, EventDetector, EventInference

Seat = Literal["self", "left", "right"]


@dataclass(frozen=True)
class PlayIdentity:
    round_id: str
    turn: int
    player: Seat

    @property
    def event_id(self) -> str:
        return "table-play:" + json.dumps((self.round_id, self.turn, self.player), ensure_ascii=False, separators=(",", ":"))


@dataclass(frozen=True)
class FrameObservation:
    round_id: str
    frame_id: str
    region: Literal["hand", "table", "settlement", "unknown"]
    action: Literal["play", "pass", "empty", "unknown"] = "unknown"
    cards: tuple[str, ...] = ()
    identity: PlayIdentity | None = None
    verified: bool = False


@dataclass
class _Turn:
    identity: PlayIdentity
    action: str
    cards: tuple[str, ...]
    conflict: bool = False


def _rank_value(value: str) -> str:
    code = normalize_rank(value)
    return {"BJ": Rank.BIG_JOKER.value, "SJ": Rank.SMALL_JOKER.value}.get(code, code)


class PlayReplay:
    """单局回放。观察从不扣牌；人工确认走已有事件幂等和原子扣牌。"""

    def __init__(self, round_id: str):
        if not round_id.strip():
            raise ValueError("牌局 ID 不能为空")
        self.round_id = round_id
        self._detector = EventDetector()
        self._turns: dict[int, _Turn] = {}
        self._frame_turns: dict[str, int] = {}

    def identity_state(self) -> dict:
        frames: dict[int, list[str]] = {}
        for frame_id, turn in self._frame_turns.items():
            frames.setdefault(turn, []).append(frame_id)
        return {
            "round_id": self.round_id,
            "turns": [
                {"turn": turn, "player": entry.identity.player, "action": entry.action,
                 "cards": list(entry.cards), "conflict": entry.conflict, "frames": sorted(frames[turn])}
                for turn, entry in sorted(self._turns.items())
            ],
        }

    @classmethod
    def from_identity_state(cls, state: dict) -> "PlayReplay":
        replay = cls(state["round_id"])
        for row in state["turns"]:
            turn = row["turn"]
            key = PlayIdentity(replay.round_id, turn, row["player"])
            frames = row["frames"]
            if (not isinstance(frames, list) or not frames or type(row["conflict"]) is not bool
                    or not isinstance(row["cards"], list) or not replay._valid_identity(key)
                    or turn in replay._turns):
                raise ValueError("复核回合存档无效")
            for index, frame in enumerate(frames):
                status = replay.observe(FrameObservation(
                    replay.round_id, frame, "table", row["action"], tuple(row["cards"]), key, True,
                )).status
                expected = DUPLICATE if index else ("PASSED" if row["action"] == "pass" else "READY")
                if status != expected:
                    raise ValueError("复核帧身份存档无效")
            replay._turns[turn].conflict = row["conflict"]
        return replay

    def get_remaining(self) -> dict[str, int]:
        return self._detector.get_counter_remaining()

    def get_history(self) -> list[EventInference]:
        return self._detector.get_history()

    def _valid_identity(self, identity: PlayIdentity) -> bool:
        return (
            isinstance(identity, PlayIdentity) and identity.round_id == self.round_id
            and type(identity.turn) is int and identity.turn > 0
            and identity.player in ("self", "left", "right")
        )

    def observe(self, frame: FrameObservation) -> EventInference:
        if frame.round_id != self.round_id:
            return EventInference(status="REVIEW", reason="帧所属牌局与当前回放不同")
        if frame.region != "table":
            return EventInference(status="OBSERVATION_ONLY", reason="非桌面出牌区，仅记录画面")
        if frame.action == "empty" and not frame.cards:
            return EventInference(status="NO_PLAY", reason="空桌面，不产生出牌事件")
        key = frame.identity
        if (not isinstance(frame.frame_id, str) or not frame.frame_id.strip()
                or frame.verified is not True or key is None or not self._valid_identity(key)):
            return EventInference(status="REVIEW", reason="桌面观察缺少已核实的帧、玩家、回合或牌局身份")
        if (frame.action not in ("play", "pass") or not isinstance(frame.cards, (list, tuple))
                or bool(frame.cards) != (frame.action == "play")
                or any(not isinstance(card, str) for card in frame.cards)):
            return EventInference(status="REVIEW", reason="动作和点数证据不一致")
        try:
            cards = tuple(sorted(_rank_value(card) for card in frame.cards))
        except ValueError:
            return EventInference(status="REVIEW", reason="存在未知点数")

        frame_turn = self._frame_turns.get(frame.frame_id)
        if frame_turn is not None and frame_turn != key.turn:
            conflict = self._turns[frame_turn]
            conflict.conflict = True
            return EventInference(status="CONFLICT", event_id=conflict.identity.event_id, reason="同一帧被绑定到不同回合")

        self._frame_turns[frame.frame_id] = key.turn
        prior = self._turns.get(key.turn)
        if prior is not None:
            if prior.conflict or (prior.identity, prior.action, prior.cards) != (key, frame.action, cards):
                prior.conflict = True
                return EventInference(status="CONFLICT", event_id=prior.identity.event_id, reason="同一回合的座位、动作或牌面证据冲突")
            return EventInference(status=DUPLICATE, event_id=key.event_id, reason="同一事件已有观察记录")
        self._turns[key.turn] = _Turn(key, frame.action, cards)
        if frame.action == "pass":
            return EventInference(status="PASSED", event_id=key.event_id, reason="过牌已记录，不扣牌")
        return EventInference(status="READY", event_id=key.event_id, cards=list(cards), reason="桌面事件等待人工确认")

    def confirm_observation(
        self, frame: FrameObservation, submit: Callable[[str, list[str]], EventInference],
    ) -> EventInference:
        """确认本次提交；若首次证据未扣成牌，允许更正后重试。"""
        observed = self.observe(frame)
        identity = frame.identity
        if observed.status not in ("READY", DUPLICATE) or identity is None:
            return observed
        accepted = False
        try:
            result = self.confirm(identity, submit=submit)
            accepted = result.status in (CONFIRMED, DUPLICATE)
            return result
        finally:
            if observed.status == "READY" and not accepted:
                del self._turns[identity.turn]
                del self._frame_turns[frame.frame_id]

    def confirm(
        self, identity: PlayIdentity, *,
        submit: Callable[[str, list[str]], EventInference] | None = None,
    ) -> EventInference:
        if not self._valid_identity(identity):
            return EventInference(status="REVIEW", reason="确认的牌局、回合或座位无效")
        turn = self._turns.get(identity.turn)
        if turn is None or turn.identity != identity:
            return EventInference(status="REVIEW", reason="没有与确认身份匹配的出牌观察")
        if turn.conflict:
            return EventInference(status="CONFLICT", event_id=identity.event_id, reason="该回合的观察证据冲突")
        if turn.action == "pass":
            return EventInference(status="PASSED", event_id=identity.event_id, reason="过牌不扣牌")
        commit = submit if submit is not None else self._detector.submit_event
        result = commit(identity.event_id, list(turn.cards))
        if result.status == DUPLICATE:
            result.event_id = identity.event_id
        return result
