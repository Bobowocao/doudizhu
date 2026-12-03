"""Frozen normal-entry end-to-end verification for feature-54-1 (rules + 5-view tracker)."""
from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from PySide6.QtWidgets import QApplication, QFileDialog

from display.main_window import MainWindow
from display.table_review import TableReviewDialog
from game_profiles.doudizhu import INITIAL_COUNTS, RANKS, TOTAL_CARDS
from rules.doudizhu_rules import classify_hand
from state.game_tracker import GamePhase, GameTracker


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def run_frozen_verification() -> dict:
    app = QApplication.instance() or QApplication([])
    records: list[dict] = []

    # Part A: Normal UI entry (MainWindow + TableReviewDialog + GameTracker) on real photo_7.jpg
    with TemporaryDirectory() as tmp:
        tmp_dir = Path(tmp)
        photo7 = ROOT / "dataset" / "raw" / "photo_7.jpg"
        window = MainWindow(tmp_dir / "out")

        orig_open = QFileDialog.getOpenFileName
        orig_save = QFileDialog.getSaveFileName
        orig_exec = TableReviewDialog.exec
        try:
            QFileDialog.getOpenFileName = staticmethod(lambda *_: (str(photo7), ""))
            window._import_single()
            pre_total = window.counter.total_remaining()
            assert pre_total == 54, f"Expected 54 before confirm, got {pre_total}"

            ui_step: dict = {"photo": "photo_7.jpg", "pre_total_remaining": pre_total}

            def confirm_ui(dialog: TableReviewDialog) -> int:
                ui_step["prefilled_cards"] = dialog.cards.text()
                ui_step["hand_type_label"] = dialog.hand_type_label.text()
                dialog.player.setCurrentIndex(dialog.player.findData("left"))
                dialog.turn.setValue(1)
                dialog.verified.setChecked(True)
                dialog.confirm_button.click()
                ui_step["dialog_status_after_confirm"] = dialog.status.text()
                # Duplicate submit on same frame/turn must not deduct again
                dialog.verified.setChecked(True)
                dialog.confirm_button.click()
                ui_step["dialog_status_after_duplicate"] = dialog.status.text()
                return 0

            TableReviewDialog.exec = confirm_ui
            window.table_review_button.click()

            post_total = window.counter.total_remaining()
            tracker = window._review_tracker()
            views = tracker.get_views()
            assert post_total == 52 and window.counter.remaining["7"] == 2
            assert views["totals"]["played_cards"] == 2
            assert views["unplayed_total"]["7"] == 2
            assert views["unplayed_total"] == window.counter.remaining

            ui_step["post_counter_remaining_7"] = window.counter.remaining["7"]
            ui_step["post_counter_total"] = post_total
            ui_step["post_tracker_played_total"] = views["totals"]["played_cards"]
            ui_step["post_tracker_unplayed_7"] = views["unplayed_total"]["7"]
            ui_step["counter_matches_tracker_unplayed"] = (views["unplayed_total"] == window.counter.remaining)
            ui_step["expected"] = "prefilled='7 7', rule_label='对子 · 主点 7（2 张）', post_total=52, duplicate_blocked=True"
            ui_step["passed"] = (
                ui_step["prefilled_cards"] == "7 7"
                and "对子" in ui_step["hand_type_label"]
                and ui_step["post_counter_total"] == 52
                and ui_step["counter_matches_tracker_unplayed"]
                and "重复" in ui_step["dialog_status_after_duplicate"]
            )
            records.append({"part": "normal_ui_entry_photo_7", **ui_step})
        finally:
            QFileDialog.getOpenFileName = orig_open
            QFileDialog.getSaveFileName = orig_save
            TableReviewDialog.exec = orig_exec
            window.close()

    # Part B: All 11 hand categories check via rules engine
    hand_type_matrix = [
        (["3"], "single"),
        (["7", "7"], "pair"),
        (["8", "8", "8"], "triple"),
        (["9", "9", "9", "4"], "triple_with_single"),
        (["J", "J", "J", "5", "5"], "triple_with_pair"),
        (["3", "4", "5", "6", "7"], "straight"),
        (["3", "3", "4", "4", "5", "5"], "double_straight"),
        (["3", "3", "3", "4", "4", "4"], "airplane"),
        (["3", "3", "3", "4", "4", "4", "7", "9"], "airplane_with_singles"),
        (["5", "5", "5", "6", "6", "6", "3", "3", "8", "8"], "airplane_with_pairs"),
        (["6", "6", "6", "6", "3", "9"], "four_with_two_singles"),
        (["8", "8", "8", "8", "3", "3", "5", "5"], "four_with_two_pairs"),
        (["2", "2", "2", "2"], "bomb"),
        (["SJ", "BJ"], "rocket"),
    ]
    matrix_rows = []
    for cards, expected_type in hand_type_matrix:
        classified = classify_hand(cards)
        actual_type = classified.hand_type.value if classified is not None else None
        matrix_rows.append({
            "cards": cards,
            "expected_type": expected_type,
            "actual_type": actual_type,
            "match": actual_type == expected_type,
        })
    assert all(r["match"] for r in matrix_rows)

    # Part C: Full 54-card 3-player game conservation & kitty non-double-counting
    self_hand = [
        "3", "4", "5", "6", "7",
        "8", "8", "9", "9", "10", "10",
        "Q", "Q", "Q", "5",
        "SJ", "BJ",
    ]
    left_hand = [
        "3", "3", "3", "4", "4", "4", "7", "10",
        "6", "6", "K", "K", "K", "K", "A", "A",
        "2",
    ]
    right_base = [
        "5", "5", "6", "7", "7", "8", "9", "10",
        "J", "J", "J", "J", "Q", "A", "A",
        "2", "2",
    ]
    kitty = ["8", "9", "2"]
    assert dict(Counter(self_hand + left_hand + right_base + kitty)) == INITIAL_COUNTS

    tracker = GameTracker("frozen-normal-entry-game-01", confidence_threshold=0.60, validate_rules=True)
    tracker.set_self_hand(self_hand)
    tracker.set_public_kitty(kitty, landlord="right", merge_into_self_hand=False)

    turns = [
        ("play", "right", ["J", "J", "J", "5", "5"]),
        ("pass", "self", []),
        ("pass", "left", []),
        ("play", "right", ["6", "7", "8", "9", "10"]),
        ("pass", "self", []),
        ("pass", "left", []),
        ("play", "right", ["A", "A"]),
        ("pass", "self", []),
        ("pass", "left", []),
        ("play", "right", ["Q"]),
        ("play", "left", ["2"]),
        ("play", "self", ["SJ", "BJ"]),
        ("pass", "right", []),
        ("pass", "left", []),
        ("play", "self", ["3", "4", "5", "6", "7"]),
        ("pass", "right", []),
        ("pass", "left", []),
        ("play", "self", ["8", "8", "9", "9", "10", "10"]),
        ("pass", "right", []),
        ("play", "left", ["K", "K", "K", "K"]),
        ("pass", "self", []),
        ("pass", "right", []),
        ("play", "left", ["3", "3", "3", "4", "4", "4", "7", "10"]),
        ("pass", "right", []),
        ("pass", "self", []),
        ("play", "left", ["6", "6"]),
        ("play", "right", ["2", "2"]),
        ("pass", "self", []),
        ("pass", "left", []),
        ("play", "right", ["7"]),
        ("pass", "self", []),
        ("play", "left", ["A"]),
        ("play", "right", ["2"]),
        ("pass", "self", []),
        ("pass", "left", []),
        ("play", "right", ["8"]),
        ("pass", "self", []),
        ("play", "left", ["A"]),
        ("pass", "right", []),
        ("pass", "self", []),
    ]

    turn_logs = []
    for idx, (action, player, cards) in enumerate(turns, 1):
        before = tracker.get_views()["totals"]
        if action == "play":
            dec = tracker.record_play_event(f"t-{idx}", player, cards, confidence=0.95, source="frozen_sim")
            assert dec.status == "CONFIRMED"
        else:
            dec = tracker.record_pass_event(f"t-{idx}", player)
            assert dec.status == "PASS_CONFIRMED"
        after_views = tracker.get_views()
        after = after_views["totals"]
        assert after["played_cards"] + after["known_hand"] + after["unknown_outside_hand"] == TOTAL_CARDS
        assert after["played_cards"] + after["unplayed_total"] == TOTAL_CARDS
        for rank in RANKS:
            assert after_views["unplayed_total"][rank] == after_views["known_hand"][rank] + after_views["unknown_outside_hand"][rank]
        turn_logs.append({
            "step": idx,
            "action": action,
            "player": player,
            "cards": cards,
            "decision": dec.status,
            "hand_type": dec.hand_play.hand_type.value if dec.hand_play else None,
            "before_totals": before,
            "after_totals": after,
        })

    tracker.mark_settlement("left")
    assert tracker.phase == GamePhase.SETTLEMENT

    # Negative safety guards
    low_conf = tracker.record_play_event("neg-1", "right", ["9"], confidence=0.40)
    assert low_conf.status == "REJECTED" or low_conf.status == "LOW_CONFIDENCE_REJECTED"

    tracker_guard = GameTracker("guard-check")
    tracker_guard.set_self_hand(["BJ"] + ["3"] * 4 + ["4"] * 4 + ["5"] * 4 + ["6"] * 4)
    tracker_guard.set_public_kitty(["7", "8", "9"], landlord="self", merge_into_self_hand=True)
    tracker_guard.set_public_kitty(["7", "8", "9"], landlord="self", merge_into_self_hand=True)
    guard_views = tracker_guard.get_views()
    low_res = tracker_guard.record_play_event("neg-low", "left", ["10"], confidence=0.55)
    opp_bj = tracker_guard.record_play_event("neg-bj", "left", ["BJ"], confidence=0.99)

    return {
        "schema": "feature54-normal-entry-evidence-v1",
        "ui_entry_checks": records,
        "all_11_hand_categories": matrix_rows,
        "full_54_game_turns_count": len(turn_logs),
        "full_54_game_final_totals": tracker.get_views()["totals"],
        "full_54_game_turns": turn_logs,
        "safety_guards": {
            "kitty_merge_idempotent_known_total": guard_views["totals"]["known_hand"],
            "kitty_merge_idempotent_unknown_total": guard_views["totals"]["unknown_outside_hand"],
            "low_confidence_status": low_res.status,
            "opponent_self_card_conflict_status": opp_bj.status,
        },
        "all_passed": (
            all(r["passed"] for r in records)
            and all(r["match"] for r in matrix_rows)
            and guard_views["totals"]["known_hand"] == 20
            and guard_views["totals"]["unknown_outside_hand"] == 34
            and low_res.status == "LOW_CONFIDENCE_REJECTED"
            and opp_bj.status == "CONFLICT_WITH_SELF_HAND"
        ),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    report = run_frozen_verification()
    text = json.dumps(report, ensure_ascii=False, indent=2) + "\n"
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(text, encoding="utf-8")
    summary = {
        "all_passed": report["all_passed"],
        "output": str(args.output),
        "output_sha256": _sha256_bytes(text.encode("utf-8")),
        "ui_checks": len(report["ui_entry_checks"]),
        "hand_categories_matched": sum(r["match"] for r in report["all_11_hand_categories"]),
        "game_turns": report["full_54_game_turns_count"],
        "final_totals": report["full_54_game_final_totals"],
    }
    print(json.dumps(summary, ensure_ascii=False))
    return 0 if report["all_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
