"""Unit tests for classic 3-player Dou Dizhu 11-category rules engine."""
from __future__ import annotations

import pytest

from rules.doudizhu_rules import HandType, can_beat, classify_hand, validate_play_turn


@pytest.mark.parametrize("cards,expected_type,expected_main,expected_seq", [
    (["3"], HandType.SINGLE, "3", 1),
    (["大"], HandType.SINGLE, "BJ", 1),
    (["K", "K"], HandType.PAIR, "K", 1),
    (["7", "7", "7"], HandType.TRIPLE, "7", 1),
    (["9", "9", "9", "4"], HandType.TRIPLE_WITH_SINGLE, "9", 1),
    (["J", "J", "J", "5", "5"], HandType.TRIPLE_WITH_PAIR, "J", 1),
    (["3", "4", "5", "6", "7"], HandType.STRAIGHT, "3", 5),
    (["10", "J", "Q", "K", "A"], HandType.STRAIGHT, "10", 5),
    (["3", "3", "4", "4", "5", "5"], HandType.DOUBLE_STRAIGHT, "3", 3),
    (["8", "8", "9", "9", "10", "10"], HandType.AIRPLANE if False else HandType.DOUBLE_STRAIGHT, "8", 3),
    (["3", "3", "3", "4", "4", "4"], HandType.AIRPLANE, "3", 2),
    (["3", "3", "3", "4", "4", "4", "7", "9"], HandType.AIRPLANE_WITH_SINGLES, "3", 2),
    (["5", "5", "5", "6", "6", "6", "3", "3", "8", "8"], HandType.AIRPLANE_WITH_PAIRS, "5", 2),
    (["6", "6", "6", "6", "3", "9"], HandType.FOUR_WITH_TWO_SINGLES, "6", 1),
    (["8", "8", "8", "8", "3", "3", "5", "5"], HandType.FOUR_WITH_TWO_PAIRS, "8", 1),
    (["2", "2", "2", "2"], HandType.BOMB, "2", 1),
    (["SJ", "BJ"], HandType.ROCKET, "BJ", 1),
])
def test_classify_all_11_classic_hand_categories(cards, expected_type, expected_main, expected_seq):
    play = classify_hand(cards)
    assert play is not None
    assert play.hand_type == expected_type
    assert play.main_rank == expected_main
    assert play.sequence_length == expected_seq
    assert play.length == len(cards)


@pytest.mark.parametrize("bad_cards", [
    [],
    "34567",
    ["J", "Q", "K", "A", "2"],       # 2 cannot be in straight
    ["Q", "K", "A", "2", "SJ"],      # Jokers cannot be in straight
    ["3", "4", "5", "6"],            # Straight < 5 cards
    ["3", "3", "4", "4"],            # Double straight < 3 pairs
    ["A", "A", "2", "2", "3", "3"],  # 2 cannot be in double straight
    ["A", "A", "A", "2", "2", "2"],  # 2 cannot be in airplane
    ["3", "3", "3", "3", "3"],       # >4 regular cards
    ["BJ", "BJ"],                    # >1 big joker
    ["SJ", "SJ"],                    # >1 small joker
    ["3", "3", "3", "4", "4", "4", "7", "7", "8", "9"],  # airplane with pairs requires pairs
    ["3", "3", "3", "4", "4", "4", "BJ", "BJ", "7", "7"],  # jokers >1
    ["3", "3", "3", "4", "4", "4", "BJ", "SJ", "7", "7"],  # jokers cannot form pair
    ["4", "4", "4", "4", "BJ", "SJ", "3", "3"],          # jokers cannot form pair in 4+2pairs
])
def test_invalid_hands_are_rejected(bad_cards):
    assert classify_hand(bad_cards) is None


def test_comparison_matrix_and_turn_validation():
    single_5 = classify_hand(["5"])
    single_2 = classify_hand(["2"])
    single_sj = classify_hand(["SJ"])
    pair_6 = classify_hand(["6", "6"])
    straight_5 = classify_hand(["3", "4", "5", "6", "7"])
    straight_6 = classify_hand(["3", "4", "5", "6", "7", "8"])
    straight_high = classify_hand(["4", "5", "6", "7", "8"])
    bomb_3 = classify_hand(["3", "3", "3", "3"])
    bomb_a = classify_hand(["A", "A", "A", "A"])
    rocket = classify_hand(["SJ", "BJ"])

    assert can_beat(single_2, single_5)
    assert can_beat(single_sj, single_2)
    assert not can_beat(pair_6, single_5)
    assert can_beat(straight_high, straight_5)
    assert not can_beat(straight_6, straight_5)

    # Bombs beat non-bombs; higher bomb beats lower bomb; rocket beats all.
    assert can_beat(bomb_3, straight_6)
    assert can_beat(bomb_a, bomb_3)
    assert not can_beat(bomb_3, bomb_a)
    assert can_beat(rocket, bomb_a)
    assert not can_beat(bomb_a, rocket)

    # Leading player cannot pass; follower can pass or beat.
    ok, _, _ = validate_play_turn(None, None, "self", [])
    assert not ok
    ok, _, _ = validate_play_turn(single_5, "self", "self", [])
    assert not ok
    ok, _, _ = validate_play_turn(single_5, "self", "left", [])
    assert ok
    ok, _, _ = validate_play_turn(single_5, "self", "left", ["4"])
    assert not ok
    ok, _, play = validate_play_turn(single_5, "self", "left", ["6"])
    assert ok and play == classify_hand(["6"])
