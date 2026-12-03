"""P0-A: incomplete observation safety gate.

When the recognition pipeline finds candidate boxes but classification
fails for some of them, those dropped candidates must travel with the
snapshot and block automatic deduction for the whole observation. A
snapshot with any dropped candidate is "incomplete" and must never be
used as a reliable baseline or auto-deducted from, even if every other
recognized result is a finite CONFIRMED card.

Coverage in this file:
- dropped evidence blocks automatic deduction (all required branches);
- counter.remove_cards is never called on any blocked path (spy);
- dropped-candidate reason is recorded accurately (classification_failed,
  never fabricated as a more specific cause);
- PipelineResult / Snapshot / SnapshotDiff serialization preserves
  dropped count, box, reason and incomplete state.
"""
import math
import sys
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import cv2
import numpy as np
import pytest

from models.card import Rank
from models.recognition import RecognitionResult
from tracking.event_detector import EventDetector
from tracking.snapshot import Snapshot, make_snapshot, make_snapshot_from_pipeline
from tracking.snapshot_comparator import compare_snapshots
from vision.card_classifier import Classification
from vision.recognition_pipeline import PipelineResult, RecognitionPipeline
from vision.image_io import write_image


DROP = {"box": [40, 10, 20, 30], "dropped": True, "reason": "classification_failed"}


def _result(rank_value, confidence, status="CONFIRMED", bbox=(0, 0, 10, 20)):
    return RecognitionResult(rank=Rank(rank_value), confidence=confidence, bbox=list(bbox), status=status)


def _snap(results, image_hash, timestamp=None, boxes_dropped=0, dropped=None):
    return make_snapshot(
        results, image_hash, timestamp=timestamp,
        boxes_dropped=boxes_dropped,
        dropped_candidates=dropped,
    )


def _install_remove_cards_spy(detector):
    """Replace counter.remove_cards with a spy that delegates on call.

    Blocked paths must never reach deduction, so the spy must never fire.
    If a regression lets a blocked path deduct, the spy would both forward
    the call (mutating the counter) and make assert_not_called() fail.
    """
    spy = MagicMock(wraps=detector.counter.remove_cards)
    detector.counter.remove_cards = spy
    return spy


def _assert_no_auto_deduction(detector, before_remaining):
    assert detector.get_counter_remaining() == before_remaining
    assert detector.get_history() == []
    assert detector.counter.get_undo_stack() == []


def test_dropped_candidate_blocks_confirmed_addition():
    detector = EventDetector()
    detector.ingest(make_snapshot([], "p0a-base", timestamp=1.0))

    pipeline_result = PipelineResult(
        results=[
            RecognitionResult(
                rank=Rank.ACE,
                confidence=0.95,
                bbox=[10, 10, 20, 30],
                status="CONFIRMED",
            )
        ],
        boxes_found=2,
        boxes_dropped=1,
        debug=[
            {
                "box": [40, 10, 20, 30],
                "dropped": True,
                "reason": "classification_failed",
            }
        ],
    )

    snapshot = make_snapshot_from_pipeline(
        pipeline_result,
        "p0a-current",
        timestamp=2.0,
    )

    before = detector.get_counter_remaining()
    baseline = detector.prev_snapshot

    assert snapshot.has_uncertain() is True
    assert snapshot.observation_complete is False
    assert snapshot.boxes_dropped == 1
    assert len(snapshot.dropped_candidates) == 1

    spy = _install_remove_cards_spy(detector)
    inference = detector.ingest(snapshot)

    assert inference.status == "UNCERTAIN"
    spy.assert_not_called()
    assert detector.is_incomplete is True
    assert detector.get_counter_remaining() == before
    assert detector.get_history() == []
    assert detector.get_pending()
    assert detector.prev_snapshot == baseline


def test_pipeline_produces_dropped_candidate_evidence_into_snapshot(tmp_path):
    img = tmp_path / "one_card.png"
    write_image(img, np.full((200, 300, 3), 128, dtype=np.uint8))

    detector = SimpleNamespace(detect=lambda binary: [(10, 10, 20, 30)])
    classifier = SimpleNamespace(
        classify=lambda gray, box: Classification(rank=None, confidence=0.0, box=box)
    )
    pipe = RecognitionPipeline(detector=detector, classifier=classifier)
    result = pipe.recognize(img)

    assert result.boxes_found == 1
    assert result.boxes_dropped == 1
    assert result.results == []

    snapshot = make_snapshot_from_pipeline(result, "pipe-drop", timestamp=2.0)
    assert snapshot.boxes_dropped == 1
    assert snapshot.observation_complete is False
    assert snapshot.has_uncertain() is True
    assert len(snapshot.dropped_candidates) == 1
    dropped = snapshot.dropped_candidates[0]
    assert dropped.get("dropped") is True
    assert dropped.get("reason") == "classification_failed"
    assert list(dropped["box"]) == [10, 10, 20, 30]


def test_classification_failed_with_finite_score_records_accurate_reason(tmp_path):
    """Finite score + unconvertible rank code must NOT be recorded as no_finite_match."""
    img = tmp_path / "one_card.png"
    write_image(img, np.full((200, 300, 3), 128, dtype=np.uint8))

    detector = SimpleNamespace(detect=lambda binary: [(10, 10, 20, 30)])
    classifier = SimpleNamespace(
        classify=lambda gray, box: Classification(
            rank=None, confidence=0.85, best_rank_code="XX", box=box
        )
    )
    pipe = RecognitionPipeline(detector=detector, classifier=classifier)
    result = pipe.recognize(img)

    assert result.boxes_found == 1
    assert result.boxes_dropped == 1
    assert result.results == []

    dropped = result.dropped_candidates[0]
    assert list(dropped["box"]) == [10, 10, 20, 30]
    assert dropped["dropped"] is True
    assert dropped["reason"] == "classification_failed"
    assert result.debug[0]["reason"] == "classification_failed"

    snapshot = make_snapshot_from_pipeline(result, "finite-bad-code", timestamp=2.0)
    assert snapshot.has_dropped_candidates is True
    assert snapshot.observation_complete is False
    assert snapshot.dropped_candidates[0]["reason"] == "classification_failed"

    tracker = EventDetector()
    tracker.ingest(make_snapshot([], "base", timestamp=1.0))
    spy = _install_remove_cards_spy(tracker)
    before = tracker.get_counter_remaining()
    inference = tracker.ingest(snapshot)
    assert inference.status == "UNCERTAIN"
    spy.assert_not_called()
    assert tracker.get_counter_remaining() == before
    assert tracker.is_incomplete is True


def test_dropped_count_positive_without_evidence_still_blocks():
    snap = _snap([_result("A", 0.95)], "count-only", boxes_dropped=2)
    assert snap.observation_complete is False
    assert snap.has_uncertain() is True

    detector = EventDetector()
    detector.ingest(_snap([], "h0", timestamp=1.0))
    before = detector.get_counter_remaining()
    spy = _install_remove_cards_spy(detector)
    r = detector.ingest(_snap([_result("A", 0.95)], "h1", timestamp=2.0, boxes_dropped=2))
    assert r.status == "UNCERTAIN"
    spy.assert_not_called()
    _assert_no_auto_deduction(detector, before)


def test_dropped_evidence_with_zero_count_still_blocks():
    snap = _snap([_result("A", 0.95)], "evidence-only", boxes_dropped=0, dropped=[dict(DROP)])
    assert snap.observation_complete is False
    assert snap.has_uncertain() is True

    detector = EventDetector()
    detector.ingest(_snap([], "h0", timestamp=1.0))
    before = detector.get_counter_remaining()
    spy = _install_remove_cards_spy(detector)
    r = detector.ingest(_snap([_result("A", 0.95)], "h1", timestamp=2.0,
                              boxes_dropped=0, dropped=[dict(DROP)]))
    assert r.status == "UNCERTAIN"
    spy.assert_not_called()
    _assert_no_auto_deduction(detector, before)


def test_empty_results_with_dropped_candidate_not_empty_table():
    detector = EventDetector()
    detector.ingest(_snap([], "h0", timestamp=1.0))
    before = detector.get_counter_remaining()
    spy = _install_remove_cards_spy(detector)
    r = detector.ingest(_snap([], "h1", timestamp=2.0, boxes_dropped=1, dropped=[dict(DROP)]))
    assert r.status == "UNCERTAIN"
    spy.assert_not_called()
    _assert_no_auto_deduction(detector, before)


def test_first_snapshot_incomplete_then_normal_still_paused():
    detector = EventDetector()
    spy = _install_remove_cards_spy(detector)
    incomplete = _snap([], "h-incomplete", timestamp=1.0, boxes_dropped=1, dropped=[dict(DROP)])
    r1 = detector.ingest(incomplete)
    assert r1.status == "UNCERTAIN"
    assert detector.is_incomplete is True
    assert detector.prev_snapshot is None

    before = detector.get_counter_remaining()
    normal = _snap([_result("A", 0.95)], "h-normal", timestamp=2.0)
    r2 = detector.ingest(normal)
    assert r2.status == "UNCERTAIN"
    spy.assert_not_called()
    assert detector.prev_snapshot is None
    _assert_no_auto_deduction(detector, before)


@pytest.mark.parametrize("side", ["prev", "curr"])
def test_either_side_incomplete_blocks_comparator(side):
    clean = Snapshot(
        snapshot_id="clean", image_hash="h-clean",
        results=(_result("A", 0.95),), timestamp=1.0,
    )
    incomplete = Snapshot(
        snapshot_id="incomplete", image_hash="h-incomplete",
        results=(_result("A", 0.95),), timestamp=2.0,
        boxes_dropped=1, dropped_candidates=(dict(DROP),),
    )
    if side == "prev":
        diff = compare_snapshots(incomplete, clean)
    else:
        diff = compare_snapshots(clean, incomplete)

    assert diff.has_uncertain is True
    assert diff.added_cards == []  # dropped candidates are never inferred as cards
    detail = next(d for d in diff.incomplete_details if d["snapshot_id"] == "incomplete")
    assert detail["observation_complete"] is False
    assert detail["boxes_dropped"] == 1
    assert detail["dropped_candidates"][0]["reason"] == "classification_failed"
    assert list(detail["dropped_candidates"][0]["box"]) == [40, 10, 20, 30]


def test_no_change_look_with_dropped_candidate_not_no_change():
    detector = EventDetector()
    detector.ingest(_snap([_result("A", 0.95)], "h0", timestamp=1.0))
    before = detector.get_counter_remaining()
    spy = _install_remove_cards_spy(detector)
    r = detector.ingest(_snap([_result("A", 0.95)], "h1", timestamp=2.0,
                              boxes_dropped=1, dropped=[dict(DROP)]))
    assert r.status == "UNCERTAIN"
    spy.assert_not_called()
    _assert_no_auto_deduction(detector, before)


def test_clear_table_look_with_dropped_candidate_not_table_cleared():
    detector = EventDetector()
    detector.ingest(_snap([_result("A", 0.95)], "h0", timestamp=1.0))
    before = detector.get_counter_remaining()
    spy = _install_remove_cards_spy(detector)
    r = detector.ingest(_snap([], "h1", timestamp=2.0, boxes_dropped=1, dropped=[dict(DROP)]))
    assert r.status == "UNCERTAIN"
    spy.assert_not_called()
    _assert_no_auto_deduction(detector, before)


def test_reimport_blocked_screenshot_no_duplicate_pending():
    detector = EventDetector()
    detector.ingest(_snap([], "h0", timestamp=1.0))
    incomplete = _snap([_result("A", 0.95)], "h-incomplete", timestamp=2.0,
                       boxes_dropped=1, dropped=[dict(DROP)])
    r1 = detector.ingest(incomplete)
    assert r1.status == "UNCERTAIN"
    pending_count = len(detector.get_pending())
    before = detector.get_counter_remaining()

    r2 = detector.ingest(incomplete)
    assert r2.status == "DUPLICATE"
    assert len(detector.get_pending()) == pending_count
    assert detector.get_counter_remaining() == before
    assert detector.get_history() == []


def test_manual_confirm_then_incomplete_prev_blocks_next_auto():
    detector = EventDetector()
    detector.ingest(_snap([], "h0", timestamp=1.0))
    curr = _snap([_result("A", 0.95)], "h1", timestamp=2.0,
                 boxes_dropped=1, dropped=[dict(DROP)])
    r = detector.ingest(curr)
    assert r.status == "UNCERTAIN"
    assert detector.get_pending()[0].proposed_cards == ["A"]

    confirmed = detector.confirm_pending(r.pending_id)
    assert confirmed is not None and confirmed.status == "CONFIRMED"
    assert detector.get_counter_remaining()["A"] == 3
    assert detector.is_incomplete is False
    # original dropped evidence must survive manual confirmation.
    assert detector.prev_snapshot.has_dropped_candidates is True

    # Spy only the subsequent automatic ingest; explicit manual confirm is allowed.
    spy = _install_remove_cards_spy(detector)
    before = detector.get_counter_remaining()
    before_history = len(detector.get_history())
    before_undo = len(detector.counter.get_undo_stack())
    r2 = detector.ingest(_snap([_result("A", 0.95), _result("K", 0.95)], "h2", timestamp=3.0))
    assert r2.status == "UNCERTAIN"
    spy.assert_not_called()
    assert detector.get_counter_remaining() == before
    assert len(detector.get_history()) == before_history
    assert len(detector.counter.get_undo_stack()) == before_undo
    assert detector.is_incomplete is True


def test_normal_complete_observation_flow_preserved():
    detector = EventDetector()
    assert detector.ingest(_snap([], "h0", timestamp=1.0)).status == "BASELINE"
    assert detector.ingest(_snap([_result("A", 0.95)], "h1", timestamp=2.0)).status == "CONFIRMED"
    assert detector.ingest(_snap([_result("A", 0.95)], "h2", timestamp=3.0)).status == "NO_CHANGE"
    assert detector.ingest(_snap([], "h3", timestamp=4.0)).status == "TABLE_CLEARED"
    detector.reset()
    assert detector.is_incomplete is False
    assert detector.get_history() == []
    assert detector.get_pending() == []
    assert detector.ingest(_snap([], "h0", timestamp=1.0)).status == "BASELINE"


@pytest.mark.parametrize(
    "status,confidence",
    [("REVIEW", 0.80), ("FAILED", 0.50), ("CONFIRMED", math.nan), ("CONFIRMED", math.inf)],
)
def test_p0b_gates_still_hold(status, confidence):
    detector = EventDetector()
    detector.ingest(_snap([], "h0", timestamp=1.0))
    before = detector.get_counter_remaining()
    spy = _install_remove_cards_spy(detector)
    r = detector.ingest(_snap([_result("A", confidence, status=status)], "h1", timestamp=2.0))
    assert r.status == "UNCERTAIN"
    spy.assert_not_called()
    _assert_no_auto_deduction(detector, before)
    assert detector.is_incomplete is True


def test_pipeline_result_to_dict_preserves_dropped_evidence():
    result = PipelineResult(
        results=[_result("A", 0.95)],
        boxes_found=2,
        boxes_dropped=1,
        debug=[dict(DROP)],
        dropped_candidates=[dict(DROP)],
    )
    d = result.to_dict()
    assert d["boxes_found"] == 2
    assert d["boxes_dropped"] == 1
    assert len(d["dropped_candidates"]) == 1
    assert d["dropped_candidates"][0]["box"] == [40, 10, 20, 30]
    assert d["dropped_candidates"][0]["dropped"] is True
    assert d["dropped_candidates"][0]["reason"] == "classification_failed"


def test_snapshot_to_dict_preserves_completeness_and_evidence():
    snap = _snap([_result("A", 0.95)], "h", timestamp=1.0, boxes_dropped=1, dropped=[dict(DROP)])
    d = snap.to_dict()
    assert d["boxes_dropped"] == 1
    assert d["observation_complete"] is False
    assert d["dropped_candidates"][0]["box"] == [40, 10, 20, 30]
    assert d["dropped_candidates"][0]["reason"] == "classification_failed"
    assert d["confirmed_counts"] == {"A": 1}
    assert d["results"][0]["rank"] == "A"
    assert d["results"][0]["confidence"] == 0.95
    assert d["results"][0]["status"] == "CONFIRMED"


@pytest.mark.parametrize("side", ["prev", "curr"])
def test_snapshot_diff_to_dict_identifies_incomplete_side(side):
    clean = Snapshot(
        snapshot_id="clean", image_hash="h-clean",
        results=(_result("A", 0.95),), timestamp=1.0,
    )
    incomplete = Snapshot(
        snapshot_id="incomplete", image_hash="h-incomplete",
        results=(_result("A", 0.95),), timestamp=2.0,
        boxes_dropped=1, dropped_candidates=(dict(DROP),),
    )
    if side == "prev":
        diff = compare_snapshots(incomplete, clean)
        expected_prev = "incomplete"
        expected_curr = "clean"
    else:
        diff = compare_snapshots(clean, incomplete)
        expected_prev = "clean"
        expected_curr = "incomplete"

    d = diff.to_dict()
    assert d["has_uncertain"] is True
    assert d["prev_snapshot_id"] == expected_prev
    assert d["curr_snapshot_id"] == expected_curr
    assert len(d["incomplete_details"]) == 1
    detail = d["incomplete_details"][0]
    assert detail["snapshot_id"] == "incomplete"
    assert detail["observation_complete"] is False
    assert detail["boxes_dropped"] == 1
    assert detail["dropped_candidates"][0]["box"] == [40, 10, 20, 30]
    assert detail["dropped_candidates"][0]["reason"] == "classification_failed"
    assert d["added"] == {}