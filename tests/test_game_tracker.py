"""Unit & offline multi-hand simulation tests for 5-view GameTracker."""
from __future__ import annotations

from collections import Counter
import math

import pytest

from game_profiles.doudizhu import INITIAL_COUNTS, RANKS, TOTAL_CARDS
from state.game_tracker import GamePhase, GameTracker


def assert_invariants(tracker: GameTracker) -> None:
    views = tracker.get_views()
    known = views["known_hand"]
    played = views["played_cards"]
    unplayed = views["unplayed_total"]
    unknown = views["unknown_outside_hand"]

    for rank in RANKS:
        assert 0 <= played[rank] <= INITIAL_COUNTS[rank]
        assert 0 <= known[rank] <= INITIAL_COUNTS[rank]
        assert 0 <= unplayed[rank] <= INITIAL_COUNTS[rank]
        assert 0 <= unknown[rank] <= INITIAL_COUNTS[rank]
        assert unplayed[rank] == INITIAL_COUNTS[rank] - played[rank]
        assert unplayed[rank] == known[rank] + unknown[rank]

    assert views["totals"]["played_cards"] + views["totals"]["unplayed_total"] == TOTAL_CARDS
    assert (
        views["totals"]["played_cards"]
        + views["totals"]["known_hand"]
        + views["totals"]["unknown_outside_hand"]
        == TOTAL_CARDS
    )


def test_five_views_and_kitty_no_double_counting():
    # Scenario A: self is landlord, 17 dealt + 3 kitty merged once -> 20 cards total.
    t1 = GameTracker("round-self-landlord")
    base_17 = ["BJ", "2", "2", "A", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "3", "3"]
    kitty_3 = ["SJ", "K", "4"]
    t1.set_self_hand(base_17)
    t1.set_public_kitty(kitty_3, landlord="self", merge_into_self_hand=True)
    # Re-calling set_public_kitty with merge=True must not double-add the 3 kitty cards.
    t1.set_public_kitty(kitty_3, landlord="self", merge_into_self_hand=True)
    assert_invariants(t1)

    views = t1.get_views()
    assert views["totals"]["known_hand"] == 20
    assert views["totals"]["unknown_outside_hand"] == 34  # two opponents hold 17 + 17 = 34
    assert views["public_kitty"] == ["SJ", "K", "4"]
    assert views["known_hand"]["SJ"] == 1
    assert views["unknown_outside_hand"]["SJ"] == 0

    # Self plays SJ: known_hand drops to 19, played becomes 1, unknown stays 34.
    dec = t1.record_play_event("e1", "self", ["SJ"], confidence=0.95)
    assert dec.status == "CONFIRMED"
    assert_invariants(t1)
    v_after = t1.get_views()
    assert v_after["totals"]["known_hand"] == 19
    assert v_after["totals"]["played_cards"] == 1
    assert v_after["totals"]["unknown_outside_hand"] == 34

    # Scenario B: opponent ("right") is landlord; kitty is part of unknown_outside_hand (no double count).
    t2 = GameTracker("round-right-landlord")
    t2.set_self_hand(base_17)
    t2.set_public_kitty(kitty_3, landlord="right", merge_into_self_hand=False)
    assert_invariants(t2)
    v2 = t2.get_views()
    assert v2["totals"]["known_hand"] == 17
    assert v2["totals"]["unknown_outside_hand"] == 37  # 17 + 20 = 37


def test_protections_against_low_conf_duplicates_conflicts_and_cross_round():
    tracker = GameTracker("round-guard-1", confidence_threshold=0.60)
    self_cards = ["BJ", "2", "2", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "3", "3", "3"]
    tracker.set_self_hand(self_cards)
    tracker.set_public_kitty(["4", "5", "6"], landlord="left")
    before = tracker.to_dict()

    # Low confidence & NaN/Inf rejected with zero mutation.
    for bad_conf in (0.59, 0.0, float("nan"), float("inf"), -math.inf):
        res = tracker.record_play_event("e-low", "left", ["4"], confidence=bad_conf)
        assert res.status == "LOW_CONFIDENCE_REJECTED"
        assert tracker.played_cards()["4"] == 0
    assert len(tracker.anomalies()) == 5

    # Opponent cannot play BJ because self holds the only BJ.
    res = tracker.record_play_event("e-impossible", "left", ["BJ"], confidence=0.99)
    assert res.status == "CONFLICT_WITH_SELF_HAND"
    assert tracker.played_cards()["BJ"] == 0

    # Cross-round event rejected.
    res = tracker.record_play_event("e-wrong-round", "left", ["4"], round_id="other-round", confidence=0.95)
    assert res.status == "ROUND_MISMATCH"

    # Valid play by left -> confirmed; duplicate ignored; conflicting payload rejected.
    res = tracker.record_play_event("e1", "left", ["4"], confidence=0.92, frame_id="frame-1")
    assert res.status == "CONFIRMED"
    dup = tracker.record_play_event("e1", "left", ["4"], confidence=0.92, frame_id="frame-1")
    assert dup.status == "DUPLICATE_IGNORED"
    conflict = tracker.record_play_event("e1", "left", ["5"], confidence=0.92)
    assert conflict.status == "CONFLICT_REJECTED"
    frame_conflict = tracker.record_play_event("e2", "right", ["5"], confidence=0.92, frame_id="frame-1")
    assert frame_conflict.status == "CONFLICT_REJECTED"
    assert tracker.played_cards()["4"] == 1 and tracker.played_cards()["5"] == 0

    # Snapshot round-trip preserves exact state; reset isolates new round.
    restored = GameTracker.from_dict(tracker.to_dict())
    assert restored.to_dict() == tracker.to_dict()
    assert_invariants(restored)

    pip = restored.to_pip_payload("unknown_outside_hand")
    assert pip["target_aspect"] == "7:1"
    assert len(pip["columns"]) == 15
    assert [c["display"] for c in pip["columns"]] == ["大", "小", "2", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "3"]
    assert pip["total_count"] == 36

    restored.reset("round-guard-2")
    assert restored.phase == GamePhase.WAITING
    assert restored.get_views()["totals"]["played_cards"] == 0
    assert restored.record_play_event("e1", "left", ["4"], round_id="round-guard-1").status == "ROUND_MISMATCH"
    assert before["round_id"] == "round-guard-1"


def test_offline_full_3_player_multi_hand_type_game_simulation():
    """Simulate a complete 54-card 3-player game covering multi-card hand types and pass resets."""
    # Exact 54-card partition:
    # 3*4, 4*4, 5*4, 6*4, 7*4, 8*4, 9*4, 10*4, J*4, Q*4, K*4, A*4, 2*4, SJ*1, BJ*1 = 54.
    self_hand = [
        "3", "4", "5", "6", "7",
        "8", "8", "9", "9", "10", "10",
        "Q", "Q", "Q", "5",
        "SJ", "BJ",
    ]  # 17 cards
    left_hand = [
        "3", "3", "3", "4", "4", "4", "7", "10",
        "6", "6", "K", "K", "K", "K", "A", "A",
        "2",
    ]  # 17 cards (contains 333444+7,10 airplane, KKKK bomb, AA pair, 66 pair, 2)
    right_base = [
        "5", "5", "6", "7", "7", "8", "9", "10",
        "J", "J", "J", "J", "Q", "A", "A",
        "2", "2",
    ]  # 17 cards
    kitty = ["8", "9", "2"]  # 3 cards -> right is landlord with 20 cards
    right_hand = right_base + kitty

    all_dealt = Counter(self_hand + left_hand + right_hand)
    assert sum(all_dealt.values()) == TOTAL_CARDS
    assert dict(all_dealt) == INITIAL_COUNTS

    tracker = GameTracker("sim-multi-type-01", confidence_threshold=0.60, validate_rules=True)
    tracker.set_self_hand(self_hand)
    tracker.set_public_kitty(kitty, landlord="right", merge_into_self_hand=False)
    assert_invariants(tracker)

    # Scripted legal 3-player sequence (landlord = right leads first):
    # Note: remaining hands are tracked alongside to verify exact card conservation.
    hands = {"self": Counter(self_hand), "left": Counter(left_hand), "right": Counter(right_hand)}
    script = [
        # Trick 1: right plays triple_with_pair JJJ+55
        ("play", "right", ["J", "J", "J", "5", "5"]),
        ("pass", "self", []),
        ("pass", "left", []),
        # Trick 2 (right leads): 6-7-8-9-10 straight (5) -> self passes -> left passes
        ("play", "right", ["6", "7", "8", "9", "10"]),
        ("pass", "self", []),
        ("pass", "left", []),
        # Trick 3 (right leads): AA pair -> self passes -> left passes
        ("play", "right", ["A", "A"]),
        ("pass", "self", []),
        ("pass", "left", []),
        # Trick 4 (right leads): Q single -> left plays 2 -> self plays SJ+BJ rocket!
        ("play", "right", ["Q"]),
        ("play", "left", ["2"]),
        ("play", "self", ["SJ", "BJ"]),
        ("pass", "right", []),
        ("pass", "left", []),
        # Trick 5 (self leads): 3-4-5-6-7 straight -> right passes -> left passes
        ("play", "self", ["3", "4", "5", "6", "7"]),
        ("pass", "right", []),
        ("pass", "left", []),
        # Trick 6 (self leads): 88-99-1010 double straight -> right passes -> left plays KKKK bomb!
        ("play", "self", ["8", "8", "9", "9", "10", "10"]),
        ("pass", "right", []),
        ("play", "left", ["K", "K", "K", "K"]),
        ("pass", "self", []),
        ("pass", "right", []),
        # Trick 7 (left leads): 333444 + 7 10 airplane_with_singles -> right passes -> self passes
        ("play", "left", ["3", "3", "3", "4", "4", "4", "7", "10"]),
        ("pass", "right", []),
        ("pass", "self", []),
        # Trick 8 (left leads): 66 pair -> right plays 22 -> self passes -> left passes
        ("play", "left", ["6", "6"]),
        ("play", "right", ["2", "2"]),
        ("pass", "self", []),
        ("pass", "left", []),
        # Trick 9 (right leads): 7 single -> self passes -> left plays A -> right plays 2 -> self passes -> left passes
        ("play", "right", ["7"]),
        ("pass", "self", []),
        ("play", "left", ["A"]),
        ("play", "right", ["2"]),
        ("pass", "self", []),
        ("pass", "left", []),
        # Trick 10 (right leads): 8 single -> self passes -> left plays A (wins!)
        ("play", "right", ["8"]),
        ("pass", "self", []),
        ("play", "left", ["A"]),
        ("pass", "right", []),
        ("pass", "self", []),
    ]

    for idx, (kind, player, cards) in enumerate(script, 1):
        eid = f"sim-{idx}"
        if kind == "play":
            for c in cards:
                assert hands[player][c] > 0, f"Script error step {idx}: {player} lacks {c}"
                hands[player][c] -= 1
            res = tracker.record_play_event(eid, player, cards, confidence=0.95, source="sim")
            assert res.status == "CONFIRMED", f"Step {idx} failed: {res}"
        else:
            res = tracker.record_pass_event(eid, player)
            assert res.status == "PASS_CONFIRMED", f"Pass step {idx} failed: {res}"
        assert_invariants(tracker)

    assert sum(hands["left"].values()) == 0
    tracker.mark_settlement("left")
    assert tracker.phase == GamePhase.SETTLEMENT
    assert tracker.winner == "left"
    # Remaining cards in self + right must equal unplayed_total!
    expected_unplayed = hands["self"] + hands["right"]
    assert {r: expected_unplayed[r] for r in RANKS} == tracker.unplayed_total()
    assert {r: hands["self"][r] for r in RANKS} == tracker.known_hand()
    assert {r: hands["right"][r] for r in RANKS} == tracker.unknown_outside_hand()
