"""Task 3 新计数器 state/card_counter.py 的单元测试。

只测新计数器，不测旧计数器、不测识别、不测界面。
失败操作的三项核查是硬性要求：返回结果、剩余牌数、事件记录、
撤销栈（历史）四处都要比对，缺一处都不算验过。
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from models.card import Card, Rank  # noqa: E402
from state.card_counter import CardCounter  # noqa: E402


def _triple(counter):
    """失败核查用：剩余、事件、撤销栈、撤销记录四项快照。"""
    return (
        counter.get_remaining(),
        [e.to_dict() for e in counter.get_events()],
        [e.to_dict() for e in counter.get_undo_stack()],
        [r.to_dict() for r in counter.get_undo_records()],
    )


def _assert_failed_unchanged(counter, before, result):
    assert result is None, "失败操作必须返回 None"
    assert _triple(counter) == before, "失败操作后剩余/事件/撤销栈/撤销记录必须全都不变"


# ---- 初始化 ----

def test_initial_total_54_and_order():
    c = CardCounter()
    assert c.total_remaining() == 54
    assert c.total_played() == 0
    assert list(c.get_remaining().keys()) == [
        "大王", "小王", "2", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "3",
    ]


def test_initial_per_rank():
    c = CardCounter()
    r = c.get_remaining()
    assert r["大王"] == 1 and r["小王"] == 1
    assert all(r[k] == 4 for k in r if k not in ("大王", "小王"))
    assert c.get_played() == {k: 0 for k in r}


def test_custom_profile_drives_initial_counts_not_hardcoded():
    # 临时改一个仍合计 54 的配置：大王改 2、3 改 3，计数器必须跟配置走。
    import tempfile
    from game_profiles.registry import load_profile
    base = load_profile()
    counts = dict(base["initial_counts"])
    counts["大王"] = 2
    counts["3"] = 3
    assert sum(counts.values()) == 54
    profile = dict(base)
    profile["initial_counts"] = counts
    with tempfile.TemporaryDirectory() as d:
        p = Path(d) / "test.json"
        p.write_text(json.dumps(profile, ensure_ascii=False), encoding="utf-8")
        c = CardCounter(profile_path=p)
        assert c.get_remaining()["大王"] == 2
        assert c.get_remaining()["3"] == 3
        assert c.total_remaining() == 54


# ---- 单张 / 多张 / 连续扣牌 ----

def test_remove_single_card():
    c = CardCounter()
    ev = c.remove_cards(["A"])
    assert ev is not None and ev.cards == ("A",) and ev.counts == {"A": 1}
    assert c.get_remaining()["A"] == 3
    assert c.total_remaining() == 53


def test_remove_single_via_remove_card_with_enum_and_card_object():
    c = CardCounter()
    assert c.remove_card(Rank.BIG_JOKER) is not None
    assert c.get_remaining()["大王"] == 0
    assert c.remove_card(Card(rank=Rank.SMALL_JOKER)) is not None
    assert c.get_remaining()["小王"] == 0


def test_remove_multiple_cards():
    c = CardCounter()
    ev = c.remove_cards(["2", "A", "K"])
    assert ev is not None and ev.counts == {"2": 1, "A": 1, "K": 1}
    assert c.get_remaining()["2"] == 3
    assert c.get_remaining()["A"] == 3
    assert c.get_remaining()["K"] == 3
    assert c.total_remaining() == 51


def test_remove_multiple_same_rank():
    c = CardCounter()
    ev = c.remove_cards(["10", "10", "10"])
    assert ev is not None and ev.counts == {"10": 3}
    assert c.get_remaining()["10"] == 1


def test_consecutive_removals():
    c = CardCounter()
    assert c.remove_cards(["3"]) is not None
    assert c.remove_cards(["3", "3"]) is not None
    assert c.get_remaining()["3"] == 1
    assert c.total_played() == 3
    assert len(c.get_events()) == 2


# ---- 牌数归零 ----

def test_deduct_joker_to_zero():
    c = CardCounter()
    assert c.remove_card("大王") is not None
    assert c.get_remaining()["大王"] == 0
    assert c.get_played()["大王"] == 1


def test_deduct_rank_to_zero():
    c = CardCounter()
    assert c.remove_cards(["3", "3", "3", "3"]) is not None
    assert c.get_remaining()["3"] == 0
    assert c.total_remaining() == 50


def test_remove_after_zero_rejected():
    c = CardCounter()
    c.remove_card("大王")
    before = _triple(c)
    _assert_failed_unchanged(c, before, c.remove_card("大王"))


# ---- 超量 / 非法：整次拒绝 + 四项不变 ----

def test_over_deduction_single_rank_rejected():
    c = CardCounter()
    before = _triple(c)
    _assert_failed_unchanged(c, before, c.remove_cards(["3"] * 5))


def test_over_deduction_after_partial_rejected():
    c = CardCounter()
    c.remove_cards(["3", "3", "3"])  # 剩 1 张
    before = _triple(c)
    _assert_failed_unchanged(c, before, c.remove_cards(["3", "3"]))


def test_over_deduction_mixed_batch_is_atomic():
    # 批量里 A 合法、3 超量：整批拒绝，连合法的 A 也不许扣。
    c = CardCounter()
    before = _triple(c)
    _assert_failed_unchanged(c, before, c.remove_cards(["A", "3", "3", "3", "3", "3"]))


def test_illegal_rank_string_rejected():
    c = CardCounter()
    before = _triple(c)
    _assert_failed_unchanged(c, before, c.remove_cards(["1"]))
    _assert_failed_unchanged(c, before, c.remove_cards(["大鬼"]))
    _assert_failed_unchanged(c, before, c.remove_cards([""]))


def test_illegal_input_none_rejected():
    c = CardCounter()
    before = _triple(c)
    _assert_failed_unchanged(c, before, c.remove_cards(None))
    _assert_failed_unchanged(c, before, c.remove_card(None))


def test_illegal_input_single_string_to_remove_cards_rejected():
    # remove_cards 只接受 list/tuple；传单个字符串 "大王" 不能被逐字拆开扣。
    c = CardCounter()
    before = _triple(c)
    _assert_failed_unchanged(c, before, c.remove_cards("大王"))


def test_illegal_input_empty_list_rejected():
    c = CardCounter()
    before = _triple(c)
    _assert_failed_unchanged(c, before, c.remove_cards([]))
    _assert_failed_unchanged(c, before, c.remove_cards(()))


def test_illegal_input_number_dict_set_bool_rejected():
    c = CardCounter()
    before = _triple(c)
    for bad in (123, 4.5, True, {"A": 1}, {"A"}, ["A", 123], ["A", None]):
        _assert_failed_unchanged(c, before, c.remove_cards(bad))


def test_mixed_valid_and_invalid_batch_rejected():
    c = CardCounter()
    before = _triple(c)
    _assert_failed_unchanged(c, before, c.remove_cards(["A", "不存在"]))


# ---- 撤销 ----

def test_undo_last_restores():
    c = CardCounter()
    c.remove_cards(["A", "K"])
    rec = c.undo_last()
    assert rec is not None
    assert rec.restored_cards == ("A", "K")
    assert rec.restored_counts == {"A": 1, "K": 1}
    assert c.get_remaining()["A"] == 4 and c.get_remaining()["K"] == 4
    assert c.total_remaining() == 54


def test_consecutive_undo_restores_in_reverse():
    c = CardCounter()
    c.remove_cards(["A"])
    c.remove_cards(["K", "K"])
    assert c.undo_last().restored_cards == ("K", "K")
    assert c.get_remaining()["K"] == 4 and c.get_remaining()["A"] == 3
    assert c.undo_last().restored_cards == ("A",)
    assert c.total_remaining() == 54


def test_undo_when_empty_returns_none_no_change():
    c = CardCounter()
    before = _triple(c)
    assert c.undo_last() is None
    assert _triple(c) == before


def test_undo_keeps_audit_log_and_adds_undo_record():
    c = CardCounter()
    ev = c.remove_cards(["Q"])
    rec = c.undo_last()
    assert rec.original_event_id == ev.event_id
    # 审计日志不删原事件（可查当初扣了什么），撤销记录另记恢复了什么。
    assert len(c.get_events()) == 1
    assert c.get_events()[0].event_id == ev.event_id
    assert len(c.get_undo_records()) == 1
    assert len(c.get_undo_stack()) == 0


def test_undo_after_reset_returns_none():
    c = CardCounter()
    c.remove_cards(["A"])
    c.reset()
    before = _triple(c)
    assert c.undo_last() is None
    assert _triple(c) == before


# ---- 重置：与撤销明确区分 ----

def test_reset_restores_54_and_clears_events_and_undo():
    c = CardCounter()
    c.remove_cards(["A"])
    c.remove_cards(["K"])
    c.undo_last()
    c.reset()
    assert c.total_remaining() == 54
    assert c.get_remaining()["A"] == 4 and c.get_remaining()["K"] == 4
    assert c.get_events() == [] and c.get_undo_stack() == [] and c.get_undo_records() == []


def test_reset_then_remove_again():
    c = CardCounter()
    c.remove_cards(["A", "A", "A", "A"])
    c.reset()
    ev = c.remove_cards(["A"])
    assert ev is not None and ev.event_id == "deduct-0001"  # 新一局事件号从头计
    assert c.get_remaining()["A"] == 3


def test_reset_vs_undo_are_different():
    c = CardCounter()
    c.remove_cards(["A"])
    c.remove_cards(["K"])
    # 撤销：只恢复最近一次 K，A 仍扣着。
    c.undo_last()
    assert c.get_remaining()["A"] == 3 and c.get_remaining()["K"] == 4
    # 重置：整局回到 54，A 也恢复。
    c.reset()
    assert c.get_remaining()["A"] == 4 and c.total_remaining() == 54


# ---- 事件记录与快照 ----

def test_event_record_contents():
    c = CardCounter()
    ev = c.remove_cards(["2", "2", "A"], source="manual")
    assert ev is not None
    assert ev.event_id == "deduct-0001"
    assert ev.cards == ("2", "2", "A")
    assert ev.counts == {"2": 2, "A": 1}
    assert ev.created_at != "" and ev.source == "manual"
    ev2 = c.remove_cards(["K"])
    assert ev2.event_id == "deduct-0002"
    assert [e.event_id for e in c.get_events()] == ["deduct-0001", "deduct-0002"]


def test_snapshot_is_a_copy_not_a_reference():
    c = CardCounter()
    c.remove_cards(["A"])
    snap = c.get_snapshot()
    snap["remaining"]["A"] = 999
    snap["initial_counts"]["A"] = 999
    snap["events"].append({"event_id": "fake"})
    snap["remaining"]["大王"] = 0
    assert c.get_remaining()["A"] == 3
    assert c.get_remaining()["大王"] == 1
    assert len(c.get_events()) == 1
    assert snap["total_remaining"] == 53 and snap["played"]["A"] == 1


def test_get_remaining_and_events_are_copies():
    c = CardCounter()
    c.remove_cards(["A"])
    remaining = c.get_remaining()
    remaining["A"] = 0
    assert c.get_remaining()["A"] == 3
    events = c.get_events()
    events.clear()
    assert len(c.get_events()) == 1
