"""P0-C: event ID uniqueness and dedup safety.

Manual events (submit_event) and system-generated events (automatic
ingest / confirm_pending) share one dedup scope. System-generated IDs
must skip any ID already used this round, so a manual evt-0001 is never
reused by a later automatic or manual-confirm event.

Scope: uniqueness is per EventDetector instance per round (reset() starts
a new round). No cross-process / cross-instance / cross-round persistence.
"""
import sys
from pathlib import Path
from unittest.mock import MagicMock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pytest

from tracking.event_detector import EventDetector
from tracking.snapshot import make_snapshot_from_cards


def _snap(cards, image_hash, ts=None):
    return make_snapshot_from_cards(cards, image_hash, timestamp=ts)


def _install_remove_cards_spy(detector):
    """Replace counter.remove_cards with a spy that delegates on call.

    Duplicate events must be rejected before deduction, so the spy must
    never fire for a duplicate submit.
    """
    spy = MagicMock(wraps=detector.counter.remove_cards)
    detector.counter.remove_cards = spy
    return spy


def test_no_conflict_system_event_keeps_format_and_success():
    d = EventDetector()
    d.ingest(_snap([], "h0", ts=1.0))
    r = d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=2.0))
    assert r.status == "CONFIRMED"
    assert r.event_id == "evt-0001"
    assert d.get_counter_remaining()["A"] == 3


@pytest.mark.parametrize("entry", ["automatic", "confirm_pending"])
def test_generated_event_skips_manual_ids(entry):
    detector = EventDetector()

    first = detector.submit_event("evt-0001", ["Q"])
    second = detector.submit_event("evt-0002", ["J"])
    assert first.status == second.status == "CONFIRMED"

    baseline = make_snapshot_from_cards([], "p0c-base", timestamp=1.0)
    assert detector.ingest(baseline).status == "BASELINE"

    cards = [("A", "CONFIRMED")]
    if entry == "confirm_pending":
        cards.append(("K", "REVIEW"))

    snapshot = make_snapshot_from_cards(cards, "p0c-current", timestamp=2.0)
    result = detector.ingest(snapshot)

    if entry == "confirm_pending":
        assert result.status == "UNCERTAIN"
        result = detector.confirm_pending(result.pending_id)

    assert result is not None
    assert result.status == "CONFIRMED"
    assert result.event_id == "evt-0003"
    assert detector.get_counter_remaining()["A"] == 3

    history = detector.get_history()
    event_ids = [event.event_id for event in history]
    assert len(event_ids) == len(set(event_ids))
    assert len(history) == 3

    counter_events = detector.counter.get_events()
    assert len(counter_events) == 3
    assert [event.counter_event_id for event in history] == [
        event.event_id for event in counter_events
    ]


def test_generated_event_skips_multiple_consecutive_manual_ids():
    d = EventDetector()
    assert d.submit_event("evt-0001", ["Q"]).status == "CONFIRMED"
    assert d.submit_event("evt-0002", ["J"]).status == "CONFIRMED"
    assert d.submit_event("evt-0003", ["10"]).status == "CONFIRMED"
    d.ingest(_snap([], "h0", ts=1.0))
    r = d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=2.0))
    assert r.status == "CONFIRMED"
    assert r.event_id == "evt-0004"


def test_manual_submit_same_id_after_auto_is_duplicate():
    d = EventDetector()
    d.ingest(_snap([], "h0", ts=1.0))
    r = d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=2.0))
    assert r.event_id == "evt-0001"

    spy = _install_remove_cards_spy(d)
    before = d.get_counter_remaining()
    dup = d.submit_event("evt-0001", ["K"])
    assert dup.status == "DUPLICATE"
    spy.assert_not_called()
    assert d.get_counter_remaining() == before
    assert len(d.get_history()) == 1


def test_manual_submit_same_id_after_confirm_is_duplicate():
    d = EventDetector()
    d.ingest(_snap([], "h0", ts=1.0))
    r = d.ingest(_snap([("A", "CONFIRMED"), ("K", "REVIEW")], "h1", ts=2.0))
    assert r.status == "UNCERTAIN"
    confirmed = d.confirm_pending(r.pending_id)
    assert confirmed is not None and confirmed.status == "CONFIRMED"
    assert confirmed.event_id == "evt-0001"

    spy = _install_remove_cards_spy(d)
    before = d.get_counter_remaining()
    dup = d.submit_event("evt-0001", ["Q"])
    assert dup.status == "DUPLICATE"
    spy.assert_not_called()
    assert d.get_counter_remaining() == before
    assert len(d.get_history()) == 1


def test_same_id_different_cards_is_duplicate():
    d = EventDetector()
    assert d.submit_event("evt-0001", ["A"]).status == "CONFIRMED"
    before = d.get_counter_remaining()
    spy = _install_remove_cards_spy(d)
    dup = d.submit_event("evt-0001", ["K", "K"])  # same ID, different cards
    assert dup.status == "DUPLICATE"
    spy.assert_not_called()
    assert d.get_counter_remaining() == before
    assert d.get_counter_remaining()["A"] == 3
    assert d.get_counter_remaining()["K"] == 4
    assert len(d.get_history()) == 1


def test_mixed_manual_auto_manual_confirm_all_unique():
    d = EventDetector()
    assert d.submit_event("evt-0001", ["Q"]).status == "CONFIRMED"
    d.ingest(_snap([], "h0", ts=1.0))
    a1 = d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=2.0))
    assert a1.event_id == "evt-0002"
    assert d.submit_event("evt-0003", ["J"]).status == "CONFIRMED"
    a2 = d.ingest(_snap([("A", "CONFIRMED"), ("K", "CONFIRMED")], "h2", ts=3.0))
    assert a2.event_id == "evt-0004"
    assert d.submit_event("evt-0005", ["10"]).status == "CONFIRMED"

    r = d.ingest(_snap(
        [("A", "CONFIRMED"), ("K", "CONFIRMED"), ("9", "CONFIRMED"), ("8", "REVIEW")],
        "h3", ts=4.0,
    ))
    assert r.status == "UNCERTAIN"
    confirmed = d.confirm_pending(r.pending_id)
    assert confirmed is not None and confirmed.status == "CONFIRMED"
    assert confirmed.event_id == "evt-0006"

    history = d.get_history()
    ids = [e.event_id for e in history]
    assert ids == ["evt-0001", "evt-0002", "evt-0003", "evt-0004", "evt-0005", "evt-0006"]
    assert len(ids) == len(set(ids))
    assert d.get_counter_remaining()["Q"] == 3
    assert d.get_counter_remaining()["A"] == 3
    assert d.get_counter_remaining()["J"] == 3
    assert d.get_counter_remaining()["K"] == 3
    assert d.get_counter_remaining()["10"] == 3
    assert d.get_counter_remaining()["9"] == 3


def test_undo_then_resubmit_same_id_is_duplicate():
    d = EventDetector()
    assert d.submit_event("evt-0001", ["A"]).status == "CONFIRMED"
    rec = d.undo_last()
    assert rec is not None and rec["restored_cards"] == ["A"]
    assert d.get_counter_remaining()["A"] == 4

    spy = _install_remove_cards_spy(d)
    dup = d.submit_event("evt-0001", ["A"])
    assert dup.status == "DUPLICATE"
    spy.assert_not_called()
    assert d.get_counter_remaining()["A"] == 4


def test_manual_id_undone_still_skipped_by_generation():
    d = EventDetector()
    assert d.submit_event("evt-0001", ["Q"]).status == "CONFIRMED"
    d.undo_last()
    d.ingest(_snap([], "h0", ts=1.0))
    r = d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=2.0))
    assert r.status == "CONFIRMED"
    assert r.event_id == "evt-0002"  # evt-0001 stays reserved by dedup


def test_reconfirm_pending_does_not_deduct_twice():
    d = EventDetector()
    d.ingest(_snap([], "h0", ts=1.0))
    r = d.ingest(_snap([("A", "CONFIRMED"), ("K", "REVIEW")], "h1", ts=2.0))
    assert r.status == "UNCERTAIN"
    confirmed = d.confirm_pending(r.pending_id)
    assert confirmed is not None and confirmed.status == "CONFIRMED"
    assert d.get_counter_remaining()["A"] == 3
    history_len = len(d.get_history())

    second = d.confirm_pending(r.pending_id)
    assert second is None
    assert d.get_counter_remaining()["A"] == 3
    assert len(d.get_history()) == history_len


def test_empty_and_over_limit_manual_submit_do_not_occupy_id():
    d = EventDetector()
    assert d.submit_event("evt-x", []).status == "INCONSISTENT"
    assert d.submit_event("evt-y", ["大王", "大王"]).status == "INCONSISTENT"
    # IDs were not consumed by the failed attempts; legal retry succeeds.
    assert d.submit_event("evt-x", ["A"]).status == "CONFIRMED"
    assert d.submit_event("evt-y", ["K"]).status == "CONFIRMED"
    assert d.get_counter_remaining()["A"] == 3
    assert d.get_counter_remaining()["K"] == 3


def test_counter_returns_none_manual_not_registered():
    d = EventDetector()
    original = d.counter.remove_cards
    d.counter.remove_cards = lambda *a, **k: None
    r = d.submit_event("evt-x", ["A"])
    assert r.status == "INCONSISTENT"
    d.counter.remove_cards = original

    assert len(d.get_history()) == 0
    # ID not consumed by the failed attempt; retry succeeds.
    r2 = d.submit_event("evt-x", ["A"])
    assert r2.status == "CONFIRMED"
    assert d.get_counter_remaining()["A"] == 3
    assert len(d.get_history()) == 1


def test_confirm_pending_counter_none_keeps_pending():
    d = EventDetector()
    d.ingest(_snap([], "h0", ts=1.0))
    r = d.ingest(_snap([("A", "CONFIRMED"), ("K", "REVIEW")], "h1", ts=2.0))
    assert r.status == "UNCERTAIN"
    pending_count = len(d.get_pending())

    original = d.counter.remove_cards
    d.counter.remove_cards = lambda *a, **k: None
    confirmed = d.confirm_pending(r.pending_id)
    assert confirmed.status == "INCONSISTENT"
    d.counter.remove_cards = original

    # pending survives a failed confirm; no success event registered.
    assert len(d.get_pending()) == pending_count
    assert len(d.get_history()) == 0
    assert d.get_counter_remaining()["A"] == 4


def test_reset_allows_reuse_of_old_id():
    d = EventDetector()
    assert d.submit_event("evt-0001", ["A"]).status == "CONFIRMED"
    assert d.get_counter_remaining()["A"] == 3
    d.reset()
    assert d.get_counter_remaining()["A"] == 4
    assert d.get_history() == []
    # new round can reuse the old ID.
    r2 = d.submit_event("evt-0001", ["K"])
    assert r2.status == "CONFIRMED"
    assert d.get_counter_remaining()["K"] == 3