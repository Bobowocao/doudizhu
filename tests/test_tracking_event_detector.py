"""Task 6：事件推断与计数器同步测试（合成快照，只验逻辑）。

快照语义：桌面出牌区快照，新增已确认牌 = 新打出的牌。
所有快照均用 make_snapshot_from_cards 现场合成，不代表真实识别。
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from state.card_counter import CardCounter
from tracking.event_detector import EventDetector
from tracking.snapshot import make_snapshot_from_cards


def _snap(cards, image_hash, ts=None):
    return make_snapshot_from_cards(cards, image_hash, timestamp=ts)


def _detector():
    return EventDetector(counter=CardCounter())


def test_baseline_first_snapshot_no_deduction():
    d = _detector()
    r = d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=1000.0))
    assert r.status == "BASELINE"
    assert d.get_counter_remaining()["A"] == 4
    assert d.get_history() == []


def test_normal_play_and_consecutive_plays():
    d = _detector()
    d.ingest(_snap([], "h0", ts=1.0))
    r1 = d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=2.0))
    assert r1.status == "CONFIRMED" and r1.cards == ["A"]
    r2 = d.ingest(_snap([("A", "CONFIRMED"), ("K", "CONFIRMED"), ("K", "CONFIRMED")], "h2", ts=3.0))
    assert r2.status == "CONFIRMED" and sorted(r2.cards) == ["K", "K"]
    assert d.get_counter_remaining()["A"] == 3
    assert d.get_counter_remaining()["K"] == 2
    assert len(d.get_history()) == 2


def test_no_change_different_hash_updates_baseline_no_deduction():
    d = _detector()
    d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=1.0))
    r = d.ingest(_snap([("A", "CONFIRMED")], "h2", ts=2.0))
    assert r.status == "NO_CHANGE"
    assert d.get_counter_remaining()["A"] == 4
    # 基准已推进：下一张只新增 K 时应只扣 K，不重复算 A。
    r2 = d.ingest(_snap([("A", "CONFIRMED"), ("K", "CONFIRMED")], "h3", ts=3.0))
    assert r2.status == "CONFIRMED" and r2.cards == ["K"]


def test_repeat_screenshot_duplicate_no_deduction_no_history_change():
    d = _detector()
    d.ingest(_snap([], "h0", ts=1.0))
    d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=2.0))
    before_remaining = d.get_counter_remaining()
    before_history = d.get_history()
    r = d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=3.0))  # 同一哈希再导
    assert r.status == "DUPLICATE"
    assert d.get_counter_remaining() == before_remaining
    assert len(d.get_history()) == len(before_history)
    assert d.get_pending() == []


def test_repeat_event_submit_duplicate():
    d = _detector()
    r1 = d.submit_event("evt-x", ["A", "A"])
    assert r1.status == "CONFIRMED"
    assert d.get_counter_remaining()["A"] == 2
    r2 = d.submit_event("evt-x", ["A", "A"])
    assert r2.status == "DUPLICATE"
    assert d.get_counter_remaining()["A"] == 2
    assert len(d.get_history()) == 1


def test_out_of_order_timestamp_ignored_and_baseline_unchanged():
    d = _detector()
    d.ingest(_snap([], "h0", ts=10.0))
    d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=11.0))
    r = d.ingest(_snap([("K", "CONFIRMED")], "h-old", ts=5.0))
    assert r.status == "OUT_OF_ORDER"
    assert d.get_counter_remaining()["K"] == 4
    # 基准未动：下一张正常快照仍与 h1 比较。
    r2 = d.ingest(_snap([("A", "CONFIRMED"), ("K", "CONFIRMED")], "h2", ts=12.0))
    assert r2.status == "CONFIRMED" and r2.cards == ["K"]


def test_low_confidence_blocks_whole_transition_and_goes_to_pending():
    d = _detector()
    d.ingest(_snap([], "h0", ts=1.0))
    r = d.ingest(_snap([("A", "CONFIRMED"), ("K", "REVIEW")], "h1", ts=2.0))
    assert r.status == "UNCERTAIN"
    assert r.pending_id is not None
    assert d.get_counter_remaining()["A"] == 4
    assert d.is_incomplete is True
    assert len(d.get_pending()) == 1
    # 已确认的 A 也不自动扣，只作复核候选。
    assert d.get_pending()[0].proposed_cards == ["A"]


def test_failed_status_also_blocks():
    d = _detector()
    d.ingest(_snap([], "h0", ts=1.0))
    r = d.ingest(_snap([("Q", "FAILED")], "h1", ts=2.0))
    assert r.status == "UNCERTAIN"
    assert d.get_counter_remaining()["Q"] == 4


def test_missed_screenshots_added_and_removed_is_uncertain():
    d = _detector()
    d.ingest(_snap([("A", "CONFIRMED")], "h0", ts=1.0))
    r = d.ingest(_snap([("K", "CONFIRMED")], "h1", ts=2.0))  # A 没了、K 来了：中间可能漏了多手
    assert r.status == "UNCERTAIN"
    assert d.get_counter_remaining()["A"] == 4
    assert d.get_counter_remaining()["K"] == 4
    assert d.is_incomplete is True


def test_removed_only_nonempty_is_uncertain():
    d = _detector()
    d.ingest(_snap([("A", "CONFIRMED"), ("K", "CONFIRMED")], "h0", ts=1.0))
    r = d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=2.0))
    assert r.status == "UNCERTAIN"
    assert d.get_counter_remaining()["A"] == 4


def test_table_cleared_updates_baseline_no_deduction():
    d = _detector()
    d.ingest(_snap([("A", "CONFIRMED")], "h0", ts=1.0))
    r = d.ingest(_snap([], "h1", ts=2.0))
    assert r.status == "TABLE_CLEARED"
    assert d.get_counter_remaining()["A"] == 4
    r2 = d.ingest(_snap([("K", "CONFIRMED")], "h2", ts=3.0))
    assert r2.status == "CONFIRMED" and r2.cards == ["K"]


def test_inconsistent_added_exceeds_counter_remaining():
    counter = CardCounter()
    counter.remove_cards(["K", "K", "K", "K"])  # K 已扣光，跟踪器外扣的
    d = EventDetector(counter=counter)
    d.ingest(_snap([], "h0", ts=1.0))
    r = d.ingest(_snap([("K", "CONFIRMED")], "h1", ts=2.0))
    assert r.status == "INCONSISTENT"
    assert d.get_counter_remaining()["K"] == 0
    assert d.is_incomplete is True
    assert d.get_history() == []


def test_incomplete_blocks_next_confirmed_transition():
    d = _detector()
    d.ingest(_snap([], "h0", ts=1.0))
    d.ingest(_snap([("A", "CONFIRMED"), ("K", "REVIEW")], "h1", ts=2.0))  # 进入不完整
    r = d.ingest(_snap([("Q", "CONFIRMED")], "h2", ts=3.0))  # 本来是正常新增，也要暂停
    assert r.status == "UNCERTAIN"
    assert d.get_counter_remaining()["Q"] == 4


def test_pending_confirm_deducts_and_clears_incomplete():
    d = _detector()
    d.ingest(_snap([], "h0", ts=1.0))
    r = d.ingest(_snap([("A", "CONFIRMED"), ("K", "REVIEW")], "h1", ts=2.0))
    assert r.status == "UNCERTAIN"
    confirmed = d.confirm_pending(r.pending_id)
    assert confirmed is not None and confirmed.status == "CONFIRMED"
    assert confirmed.cards == ["A"]
    assert d.get_counter_remaining()["A"] == 3
    assert d.is_incomplete is False
    assert d.get_pending() == []
    # 基准已推进到 h1：下一张只新增 Q 时只扣 Q。
    r2 = d.ingest(_snap([("A", "CONFIRMED"), ("K", "REVIEW"), ("Q", "CONFIRMED")], "h2", ts=3.0))
    # h1 本身含不确定牌，基准推进后仍含不确定，下一转移仍被阻止——这是保守规则。
    assert r2.status == "UNCERTAIN"


def test_pending_confirm_empty_proposed_does_not_deduct():
    d = _detector()
    d.ingest(_snap([("A", "CONFIRMED"), ("K", "CONFIRMED")], "h0", ts=1.0))
    r = d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=2.0))  # 只减少，候选为空
    assert r.status == "UNCERTAIN"
    assert d.confirm_pending(r.pending_id) is None
    assert d.get_counter_remaining()["A"] == 4
    assert len(d.get_pending()) == 1


def test_pending_confirm_unknown_id_returns_none():
    d = _detector()
    assert d.confirm_pending("pending-9999") is None


def test_undo_last_restores_counter_and_history():
    d = _detector()
    d.ingest(_snap([], "h0", ts=1.0))
    d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=2.0))
    d.ingest(_snap([("A", "CONFIRMED"), ("K", "CONFIRMED")], "h2", ts=3.0))
    rec = d.undo_last()
    assert rec is not None and rec["restored_cards"] == ["K"]
    assert d.get_counter_remaining()["K"] == 4
    assert len(d.get_history()) == 1
    rec2 = d.undo_last()
    assert rec2["restored_cards"] == ["A"]
    assert d.get_counter_remaining()["A"] == 4
    assert d.undo_last() is None


def test_undo_mismatch_with_outside_counter_change_refused():
    d = _detector()
    d.ingest(_snap([], "h0", ts=1.0))
    d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=2.0))
    # 跟踪器外又扣了一张 K，计数器撤销栈顶不再是跟踪器的 A 事件。
    d.counter.remove_cards(["K"])
    before = d.get_counter_remaining()
    assert d.undo_last() is None
    assert d.get_counter_remaining() == before
    assert len(d.get_history()) == 1
    assert d.is_incomplete is True


def test_reset_clears_all_and_allows_reimport():
    d = _detector()
    d.ingest(_snap([], "h0", ts=1.0))
    d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=2.0))
    d.reset()
    assert d.get_counter_remaining()["A"] == 4
    assert d.get_history() == [] and d.get_pending() == []
    assert d.is_incomplete is False
    # 同一哈希在新局里可重新导入（去重已清），第一张仍是基准。
    r = d.ingest(_snap([("A", "CONFIRMED")], "h1", ts=1.0))
    assert r.status == "BASELINE"


def test_submit_event_empty_and_over_limit_rejected():
    d = _detector()
    assert d.submit_event("e1", []).status == "INCONSISTENT"
    assert d.submit_event("e2", ["大王", "大王"]).status == "INCONSISTENT"
    assert d.get_counter_remaining()["大王"] == 1
