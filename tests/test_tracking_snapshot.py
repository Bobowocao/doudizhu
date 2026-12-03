"""Task 6：快照、比较、去重测试（合成快照，只验逻辑）。

合成快照用 tracking/snapshot.py 的 make_snapshot_from_cards 建，
只用于验状态跟踪逻辑，不代表真实识别结果。
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pytest

from tracking.deduplicator import Deduplicator
from tracking.snapshot import make_snapshot_from_cards
from tracking.snapshot_comparator import compare_snapshots


def _snap(cards, image_hash, ts=None):
    return make_snapshot_from_cards(cards, image_hash, timestamp=ts)


def test_snapshot_confirmed_and_uncertain_partition():
    s = _snap([("A", "CONFIRMED"), ("K", "REVIEW"), ("Q", "FAILED")], "h1")
    assert s.confirmed_counts() == {"A": 1}
    assert s.total_confirmed() == 1
    assert s.has_uncertain() is True
    assert len(s.uncertain_results()) == 2
    assert _snap([("A", "CONFIRMED")], "h2").has_uncertain() is False


def test_snapshot_ids_unique_for_different_calls():
    a = _snap([("A", "CONFIRMED")], "h1")
    b = _snap([("A", "CONFIRMED")], "h1")
    assert a.snapshot_id != b.snapshot_id  # 去重靠哈希，不靠快照号


def test_comparator_added_removed_unchanged_multiset():
    prev = _snap([("A", "CONFIRMED"), ("A", "CONFIRMED"), ("K", "CONFIRMED")], "h1")
    curr = _snap([("A", "CONFIRMED"), ("A", "CONFIRMED"), ("A", "CONFIRMED"), ("Q", "CONFIRMED")], "h2")
    d = compare_snapshots(prev, curr)
    assert d.added == {"A": 1, "Q": 1}
    assert d.removed == {"K": 1}
    assert d.unchanged == {"A": 2}
    assert d.has_uncertain is False


def test_comparator_empty_and_identical():
    prev = _snap([], "h1")
    curr = _snap([], "h2")
    d = compare_snapshots(prev, curr)
    assert d.added == {} and d.removed == {} and d.unchanged == {}
    same = compare_snapshots(_snap([("A", "CONFIRMED")], "h1"), _snap([("A", "CONFIRMED")], "h2"))
    assert same.added == {} and same.removed == {} and same.unchanged == {"A": 1}


def test_comparator_uncertain_flag_from_either_side():
    prev = _snap([("A", "CONFIRMED")], "h1")
    curr = _snap([("A", "CONFIRMED"), ("K", "REVIEW")], "h2")
    d = compare_snapshots(prev, curr)
    assert d.has_uncertain is True
    assert len(d.uncertain_details) == 1
    assert d.added == {}  # 不确定牌不进已确认比较集合


def test_comparator_requires_two_snapshots():
    with pytest.raises(ValueError):
        compare_snapshots(None, _snap([], "h2"))


def test_deduplicator_image_and_event():
    d = Deduplicator()
    assert d.is_duplicate_image("abc") is False
    assert d.mark_image("abc") is True
    assert d.is_duplicate_image("abc") is True
    assert d.mark_image("abc") is False
    assert d.mark_event("evt-0001") is True
    assert d.is_duplicate_event("evt-0001") is True
    assert d.mark_event("evt-0001") is False
    d.reset()
    assert d.is_duplicate_image("abc") is False
    assert d.is_duplicate_event("evt-0001") is False
