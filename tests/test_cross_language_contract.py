"""Verify Python rules & 5-view tracker against shared cross-language JSON contracts."""
from __future__ import annotations

import json
from pathlib import Path

from game_profiles.doudizhu import RANKS
from rules.doudizhu_rules import HandType, can_beat, classify_hand
from state.game_tracker import GameTracker

CONTRACT_DIR = Path(__file__).resolve().parents[1] / "contracts" / "cross_language_v1"

# Map Swift camelCase HandType enum raw names in shared contract to Python HandType
_TYPE_MAP = {
    "single": HandType.SINGLE.value,
    "pair": HandType.PAIR.value,
    "triple": HandType.TRIPLE.value,
    "tripleWithSingle": HandType.TRIPLE_WITH_SINGLE.value,
    "tripleWithPair": HandType.TRIPLE_WITH_PAIR.value,
    "straight": HandType.STRAIGHT.value,
    "doubleStraight": HandType.DOUBLE_STRAIGHT.value,
    "airplane": HandType.AIRPLANE.value,
    "airplaneWithSingles": HandType.AIRPLANE_WITH_SINGLES.value,
    "airplaneWithPairs": HandType.AIRPLANE_WITH_PAIRS.value,
    "fourWithTwoSingles": HandType.FOUR_WITH_TWO_SINGLES.value,
    "fourWithTwoPairs": HandType.FOUR_WITH_TWO_PAIRS.value,
    "bomb": HandType.BOMB.value,
    "rocket": HandType.ROCKET.value,
}


def test_python_matches_cross_language_rules_contract():
    doc = json.loads((CONTRACT_DIR / "rules_vectors.json").read_text(encoding="utf-8"))

    for case in doc["classify_cases"]:
        play = classify_hand(case["cards"])
        if case["expected_type"] is None:
            assert play is None, f"{case['id']} expected None, got {play}"
        else:
            assert play is not None, f"{case['id']} expected {case['expected_type']}, got None"
            assert play.hand_type.value == _TYPE_MAP[case["expected_type"]], case["id"]
            assert play.main_rank == case["expected_main"], case["id"]
            assert play.length == case["expected_len"], case["id"]
            assert play.sequence_length == case["expected_seq"], case["id"]

    for case in doc["beat_cases"]:
        play = classify_hand(case["play"])
        target = classify_hand(case["target"])
        assert play is not None and target is not None, case["id"]
        assert can_beat(play, target) is case["expected"], case["id"]


def test_python_matches_cross_language_tracker_contract():
    doc = json.loads((CONTRACT_DIR / "tracker_vectors.json").read_text(encoding="utf-8"))

    for scenario in doc["scenarios"]:
        tracker = GameTracker(scenario["round_id"], confidence_threshold=0.60, validate_rules=True)
        tracker.set_self_hand(scenario["self_hand"])
        kitty = scenario["kitty"]
        tracker.set_public_kitty(
            kitty["cards"],
            landlord=kitty["landlord"],
            merge_into_self_hand=kitty["merge_into_self_hand"],
        )

        for step in scenario["steps"]:
            op = step["op"]
            if op == "set_public_kitty_again":
                tracker.set_public_kitty(
                    step["cards"],
                    landlord=step["landlord"],
                    merge_into_self_hand=step["merge_into_self_hand"],
                )
            elif op == "play":
                dec = tracker.record_play_event(
                    step["event_id"], step["player"], step["cards"],
                    confidence=step.get("confidence"),
                )
                ok = dec.status in ("CONFIRMED", "DUPLICATE_IGNORED")
                assert ok is step["expected_ok"], f"{scenario['id']} {step['event_id']}: {dec}"
            elif op == "pass":
                dec = tracker.record_pass_event(step["event_id"], step["player"])
                ok = dec.status in ("PASS_CONFIRMED", "DUPLICATE_IGNORED")
                assert ok is step["expected_ok"], f"{scenario['id']} {step['event_id']}: {dec}"
            else:
                raise AssertionError(f"Unknown op: {op}")

        views = tracker.get_views()
        exp = scenario["expected_views"]
        assert views["totals"] == exp["totals"]
        assert views["public_kitty"] == exp["public_kitty"]
        for rank, val in exp["played_subset"].items():
            assert views["played_cards"][rank] == val
        for rank, val in exp["unknown_subset"].items():
            assert views["unknown_outside_hand"][rank] == val

        pip = tracker.to_pip_payload("unknown_outside_hand")
        assert [c["rank"] for c in pip["columns"]] == exp["pip_order"]
        assert pip["total_count"] == exp["pip_unknown_total"]
        assert len(tracker.anomalies()) >= exp["min_anomalies"]
        assert [c["rank"] for c in pip["columns"]] == RANKS
