"""P0-B: non-finite confidence must never authorize automatic deduction."""
import math
import sys
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pytest

from models.card import Rank
from models.recognition import RecognitionResult
from state.counter import CardCounter, Detection
from tracking.event_detector import EventDetector
from tracking.snapshot import Snapshot, make_snapshot, make_snapshot_from_pipeline
from tracking.snapshot_comparator import compare_snapshots
from vision.confidence import classify_status


NON_FINITE = [
    pytest.param(math.nan, id="nan"),
    pytest.param(math.inf, id="positive-inf"),
    pytest.param(-math.inf, id="negative-inf"),
]


def _assert_original_confidence(actual, expected):
    if math.isnan(expected):
        assert math.isnan(actual)
    else:
        assert actual == expected


@pytest.mark.parametrize("value", NON_FINITE)
@pytest.mark.parametrize("custom_thresholds", [False, True], ids=["default", "custom"])
def test_non_finite_confidence_is_failed(value, custom_thresholds):
    thresholds = {"auto_confirm": 0.90, "review": 0.70} if custom_thresholds else {}
    assert classify_status(value, **thresholds) == "FAILED"


@pytest.mark.parametrize("input_kind", ["detection", "dict"])
def test_non_finite_confidence_never_deducts_in_legacy_counter(input_kind):
    counter = CardCounter(threshold=0.60)
    values = [("A", math.nan), ("K", math.inf), ("Q", -math.inf)]
    detections = [Detection(rank, value) for rank, value in values]
    if input_kind == "dict":
        detections = [{"rank": rank, "confidence": value} for rank, value in values]

    result = counter.apply(detections, source="non-finite", image_hash="non-finite")

    assert result.deducted == []
    assert counter.total_remaining() == 54
    assert all(counter.remaining[rank] == 4 for rank, _ in values)
    assert [d.rank for d in result.pending] == ["A", "K", "Q"]
    assert [d["rank"] for d in counter.pending] == ["A", "K", "Q"]
    assert counter.history[-1]["deducted"] == []
    for i, (_, value) in enumerate(values):
        _assert_original_confidence(result.pending[i].confidence, value)
        _assert_original_confidence(counter.pending[i]["confidence"], value)
        _assert_original_confidence(counter.history[-1]["pending"][i]["confidence"], value)
    repeat = counter.apply(detections, image_hash="non-finite")
    assert repeat.duplicate is True
    assert counter.total_remaining() == 54
    assert len(counter.pending) == 3


@pytest.mark.parametrize(
    "value,deducted,pending,remaining",
    [(0.599, [], 1, 4), (0.60, ["A"], 0, 3), (0.95, ["A"], 0, 3)],
)
def test_legacy_finite_confidence_threshold_behavior_is_preserved(value, deducted, pending, remaining):
    counter = CardCounter()
    result = counter.apply([Detection("A", value)])
    assert result.deducted == deducted
    assert len(result.pending) == pending
    assert counter.remaining["A"] == remaining


@pytest.mark.parametrize("value", NON_FINITE)
@pytest.mark.parametrize("entry", ["factory", "pipeline", "direct"])
def test_snapshot_non_finite_confirmed_result_is_uncertain(value, entry):
    result = RecognitionResult(rank=Rank.ACE, confidence=value, bbox=[], status="CONFIRMED")
    if entry == "pipeline":
        snapshot = make_snapshot_from_pipeline(SimpleNamespace(results=[result]), "invalid")
    elif entry == "direct":
        snapshot = Snapshot(snapshot_id="direct", image_hash="invalid", results=(result,))
    else:
        snapshot = make_snapshot([result], image_hash="invalid")

    assert snapshot.confirmed_counts() == {}
    assert snapshot.confirmed_cards() == []
    assert snapshot.total_confirmed() == 0
    assert snapshot.has_uncertain() is True
    assert snapshot.uncertain_results() == [result]
    assert snapshot.results[0] is result
    assert result.status == "CONFIRMED"  # Preserve raw evidence, distrust at consumption.
    _assert_original_confidence(result.confidence, value)
    serialized = snapshot.to_dict()
    assert serialized["confirmed_counts"] == {}
    assert len(serialized["uncertain"]) == 1
    _assert_original_confidence(serialized["results"][0]["confidence"], value)
    _assert_original_confidence(serialized["uncertain"][0]["confidence"], value)


@pytest.mark.parametrize("status", ["REVIEW", "FAILED"])
def test_snapshot_finite_unconfirmed_status_stays_uncertain(status):
    result = RecognitionResult(rank=Rank.ACE, confidence=0.95, status=status)
    snapshot = make_snapshot([result], "finite-unconfirmed")
    assert snapshot.confirmed_counts() == {}
    assert snapshot.confirmed_cards() == []
    assert snapshot.uncertain_results() == [result]
    assert snapshot.has_uncertain() is True


def test_snapshot_finite_confirmed_result_remains_reliable():
    result = RecognitionResult(rank=Rank.ACE, confidence=0.95, status="CONFIRMED")
    snapshot = make_snapshot([result], "finite-confirmed")
    assert snapshot.confirmed_counts() == {"A": 1}
    assert snapshot.confirmed_cards() == ["A"]
    assert snapshot.total_confirmed() == 1
    assert snapshot.uncertain_results() == []
    assert snapshot.has_uncertain() is False


@pytest.mark.parametrize("value", NON_FINITE)
@pytest.mark.parametrize("invalid_side", ["previous", "current"])
def test_non_finite_snapshot_blocks_entire_automatic_transition(value, invalid_side):
    invalid = RecognitionResult(rank=Rank.KING, confidence=value, status="CONFIRMED")
    ace = RecognitionResult(rank=Rank.ACE, confidence=0.95, status="CONFIRMED")
    king = RecognitionResult(rank=Rank.KING, confidence=0.95, status="CONFIRMED")
    if invalid_side == "previous":
        previous = make_snapshot([invalid], "previous", timestamp=1.0)
        current = make_snapshot([king, ace], "current", timestamp=2.0)
    else:
        previous = make_snapshot([], "previous", timestamp=1.0)
        current = make_snapshot([invalid, ace], "current", timestamp=2.0)

    detector = EventDetector()
    assert detector.ingest(previous).status == "BASELINE"
    before = detector.get_counter_remaining()
    inference = detector.ingest(current)

    assert inference.status == "UNCERTAIN"
    assert detector.get_counter_remaining() == before
    assert detector.get_history() == []
    assert detector.is_incomplete is True
    assert inference.pending_id is not None
    diff = compare_snapshots(previous, current)
    assert diff.has_uncertain is True
    assert len(diff.uncertain_details) == 1
    _assert_original_confidence(diff.uncertain_details[0]["confidence"], value)
    if invalid_side == "current":
        assert diff.added == {"A": 1}
        assert detector.get_pending()[0].proposed_cards == ["A"]