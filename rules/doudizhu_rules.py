"""Classic 3-player Dou Dizhu hand classification and turn comparison rules.

Scope:
- Standard 54-card deck only: BJ (1), SJ (1), 2, A, K, Q, J, 10, 9, 8, 7, 6, 5, 4, 3 (4 each).
- Covers all 11 standard hand categories (14 concrete HandType variants distinguishing
  unpaired vs paired attachments where comparison differs):
  single, pair, triple, triple_with_single, triple_with_pair,
  straight, double_straight, airplane, airplane_with_singles, airplane_with_pairs,
  four_with_two_singles, four_with_two_pairs, bomb, rocket.
- Pure standard-library logic for deterministic cross-platform porting (Python -> Swift).
"""
from __future__ import annotations

from collections import Counter
from dataclasses import dataclass
from enum import Enum
from typing import Iterable

from game_profiles.doudizhu import INITIAL_COUNTS, normalize_rank

RANK_ORDER: tuple[str, ...] = ("3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K", "A", "2", "SJ", "BJ")
RANK_POWER: dict[str, int] = {rank: idx for idx, rank in enumerate(RANK_ORDER)}
_MAX_SEQUENCE_POWER = RANK_POWER["A"]  # 2, SJ, BJ cannot appear in straights/double-straights/airplanes


class HandType(str, Enum):
    SINGLE = "single"
    PAIR = "pair"
    TRIPLE = "triple"
    TRIPLE_WITH_SINGLE = "triple_with_single"
    TRIPLE_WITH_PAIR = "triple_with_pair"
    STRAIGHT = "straight"
    DOUBLE_STRAIGHT = "double_straight"
    AIRPLANE = "airplane"
    AIRPLANE_WITH_SINGLES = "airplane_with_singles"
    AIRPLANE_WITH_PAIRS = "airplane_with_pairs"
    FOUR_WITH_TWO_SINGLES = "four_with_two_singles"
    FOUR_WITH_TWO_PAIRS = "four_with_two_pairs"
    BOMB = "bomb"
    ROCKET = "rocket"


@dataclass(frozen=True)
class HandPlay:
    """Validated Dou Dizhu play with canonical rank sequence and comparison key."""

    hand_type: HandType
    main_rank: str
    main_power: int
    length: int
    sequence_length: int
    cards: tuple[str, ...]

    def to_dict(self) -> dict:
        return {
            "hand_type": self.hand_type.value,
            "main_rank": self.main_rank,
            "main_power": self.main_power,
            "length": self.length,
            "sequence_length": self.sequence_length,
            "cards": list(self.cards),
        }


def rank_power(rank: str) -> int:
    return RANK_POWER[normalize_rank(rank)]


def _canonical_cards(cards: Iterable[str]) -> tuple[str, ...]:
    normalized = [normalize_rank(c) for c in cards]
    return tuple(sorted(normalized, key=lambda r: (RANK_POWER[r], r)))


def _is_consecutive_powers(powers: list[int]) -> bool:
    if not powers:
        return False
    return all(powers[i] + 1 == powers[i + 1] for i in range(len(powers) - 1))


def _find_airplane_sequences(counts: Counter[str], seq_len: int) -> list[list[str]]:
    """Return all consecutive rank runs of length `seq_len` (each count >= 3, rank <= A), highest start first."""
    eligible = sorted(
        (r for r, c in counts.items() if c >= 3 and RANK_POWER[r] <= _MAX_SEQUENCE_POWER),
        key=lambda r: RANK_POWER[r],
    )
    runs: list[list[str]] = []
    for i in range(len(eligible) - seq_len + 1):
        window = eligible[i : i + seq_len]
        if _is_consecutive_powers([RANK_POWER[r] for r in window]):
            runs.append(window)
    runs.sort(key=lambda w: RANK_POWER[w[0]], reverse=True)
    return runs


def classify_hand(cards: Iterable[str]) -> HandPlay | None:
    """Classify cards into a valid classic 3-player Dou Dizhu HandPlay, or None if invalid."""
    if isinstance(cards, (str, bytes)):
        return None
    try:
        canonical = _canonical_cards(cards)
    except (ValueError, TypeError):
        return None
    n = len(canonical)
    if n == 0:
        return None

    counts = Counter(canonical)
    for rank, count in counts.items():
        if count > INITIAL_COUNTS[rank]:
            return None

    unique_count = len(counts)
    freq_sorted = sorted((c, RANK_POWER[r], r) for r, c in counts.items())

    # 1 card: single
    if n == 1:
        r = canonical[0]
        return HandPlay(HandType.SINGLE, r, RANK_POWER[r], 1, 1, canonical)

    # 2 cards: rocket or pair
    if n == 2:
        if set(counts.keys()) == {"BJ", "SJ"}:
            return HandPlay(HandType.ROCKET, "BJ", RANK_POWER["BJ"], 2, 1, canonical)
        if unique_count == 1:
            r = canonical[0]
            return HandPlay(HandType.PAIR, r, RANK_POWER[r], 2, 1, canonical)
        return None

    # 3 cards: triple
    if n == 3:
        if unique_count == 1:
            r = canonical[0]
            return HandPlay(HandType.TRIPLE, r, RANK_POWER[r], 3, 1, canonical)
        return None

    # 4 cards: bomb or triple_with_single
    if n == 4:
        if unique_count == 1:
            r = canonical[0]
            return HandPlay(HandType.BOMB, r, RANK_POWER[r], 4, 1, canonical)
        if [c for c, _, _ in freq_sorted] == [1, 3]:
            main_r = freq_sorted[1][2]
            return HandPlay(HandType.TRIPLE_WITH_SINGLE, main_r, RANK_POWER[main_r], 4, 1, canonical)
        return None

    # 5 cards: triple_with_pair or straight(5)
    if n == 5 and [c for c, _, _ in freq_sorted] == [2, 3]:
        main_r = freq_sorted[1][2]
        return HandPlay(HandType.TRIPLE_WITH_PAIR, main_r, RANK_POWER[main_r], 5, 1, canonical)

    # Straight (>= 5 unique consecutive cards up to A)
    if n >= 5 and unique_count == n:
        powers = [RANK_POWER[r] for r in canonical]
        if powers[-1] <= _MAX_SEQUENCE_POWER and _is_consecutive_powers(powers):
            main_r = canonical[0]
            return HandPlay(HandType.STRAIGHT, main_r, powers[0], n, n, canonical)

    # Double straight (>= 3 consecutive pairs up to A)
    if n >= 6 and n % 2 == 0 and all(c == 2 for c in counts.values()):
        seq_ranks = sorted(counts.keys(), key=lambda r: RANK_POWER[r])
        powers = [RANK_POWER[r] for r in seq_ranks]
        if powers[-1] <= _MAX_SEQUENCE_POWER and _is_consecutive_powers(powers):
            main_r = seq_ranks[0]
            return HandPlay(HandType.DOUBLE_STRAIGHT, main_r, powers[0], n, len(seq_ranks), canonical)

    # Pure airplane (>= 2 consecutive triples up to A)
    if n >= 6 and n % 3 == 0 and all(c == 3 for c in counts.values()):
        seq_ranks = sorted(counts.keys(), key=lambda r: RANK_POWER[r])
        powers = [RANK_POWER[r] for r in seq_ranks]
        if powers[-1] <= _MAX_SEQUENCE_POWER and _is_consecutive_powers(powers):
            main_r = seq_ranks[0]
            return HandPlay(HandType.AIRPLANE, main_r, powers[0], n, len(seq_ranks), canonical)

    # Four with two singles (6 cards)
    if n == 6:
        fours = [r for r, c in counts.items() if c == 4]
        if len(fours) == 1:
            main_r = fours[0]
            return HandPlay(HandType.FOUR_WITH_TWO_SINGLES, main_r, RANK_POWER[main_r], 6, 1, canonical)

    # Four with two pairs (8 cards)
    if n == 8:
        fours = sorted((r for r, c in counts.items() if c == 4), key=lambda r: RANK_POWER[r], reverse=True)
        for main_r in fours:
            rem = Counter(counts)
            rem[main_r] -= 4
            if rem[main_r] == 0:
                del rem[main_r]
            if (
                sum(rem.values()) == 4
                and "BJ" not in rem
                and "SJ" not in rem
                and all(v % 2 == 0 for v in rem.values())
            ):
                return HandPlay(HandType.FOUR_WITH_TWO_PAIRS, main_r, RANK_POWER[main_r], 8, 1, canonical)

    # Airplane with singles (4 * k cards, k >= 2)
    if n >= 8 and n % 4 == 0:
        k = n // 4
        runs = _find_airplane_sequences(counts, k)
        if runs:
            best = runs[0]
            main_r = best[0]
            return HandPlay(HandType.AIRPLANE_WITH_SINGLES, main_r, RANK_POWER[main_r], n, k, canonical)

    # Airplane with pairs (5 * k cards, k >= 2)
    if n >= 10 and n % 5 == 0:
        k = n // 5
        for seq in _find_airplane_sequences(counts, k):
            rem = Counter(counts)
            for r in seq:
                rem[r] -= 3
                if rem[r] == 0:
                    del rem[r]
            if (
                sum(rem.values()) == 2 * k
                and "BJ" not in rem
                and "SJ" not in rem
                and all(v % 2 == 0 for v in rem.values())
            ):
                main_r = seq[0]
                return HandPlay(HandType.AIRPLANE_WITH_PAIRS, main_r, RANK_POWER[main_r], n, k, canonical)

    return None


def can_beat(play: HandPlay, target: HandPlay) -> bool:
    """Return True if `play` legally beats `target` under classic 3-player Dou Dizhu rules."""
    if target.hand_type == HandType.ROCKET:
        return False
    if play.hand_type == HandType.ROCKET:
        return True
    if play.hand_type == HandType.BOMB:
        if target.hand_type != HandType.BOMB:
            return True
        return play.main_power > target.main_power
    if target.hand_type == HandType.BOMB:
        return False
    if play.hand_type != target.hand_type:
        return False
    if play.length != target.length or play.sequence_length != target.sequence_length:
        return False
    return play.main_power > target.main_power


def validate_play_turn(
    active_play: HandPlay | None,
    active_player: str | None,
    player: str,
    cards: Iterable[str] | None,
) -> tuple[bool, str, HandPlay | None]:
    """Validate a player's turn action (play or pass) against current trick state."""
    if player not in ("self", "left", "right"):
        return False, f"非法玩家座位: {player!r}", None
    card_list = [] if cards is None else list(cards)
    if not card_list:
        if active_play is None or active_player == player:
            return False, "当前拥有领出权，不能过牌", None
        return True, "合法过牌", None
    play = classify_hand(card_list)
    if play is None:
        return False, "不合法的斗地主牌型", None
    if active_play is not None and active_player != player:
        if not can_beat(play, active_play):
            return False, f"牌型或大小压不过当前桌面牌 ({active_play.hand_type.value})", None
    return True, "合法出牌", play
