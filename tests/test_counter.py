import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pytest
from state.counter import CardCounter, Detection


def test_initial_counts():
    c = CardCounter()
    assert c.total_remaining() == 54
    assert c.remaining["BJ"] == 1 and c.remaining["SJ"] == 1
    assert c.remaining["2"] == 4 and c.remaining["3"] == 4
    assert len(c.display_rows()) == 15
    assert c.display_rows()[0][0] == "大" and c.display_rows()[-1][0] == "3"


def test_apply_deducts_confirmed():
    c = CardCounter()
    r = c.apply([Detection("2", 0.95), Detection("A", 0.9)], source="t.png", image_hash="h1")
    assert r.deducted == ["2", "A"]
    assert c.remaining["2"] == 3 and c.remaining["A"] == 3


def test_duplicate_screenshot_not_deducted_twice():
    c = CardCounter()
    dets = [Detection("K", 0.95)]
    c.apply(dets, source="a.png", image_hash="same-hash")
    r2 = c.apply(dets, source="a.png", image_hash="same-hash")
    assert r2.duplicate is True
    assert c.remaining["K"] == 3  # 只扣一次，不是 2


def test_low_confidence_not_deducted():
    c = CardCounter()
    r = c.apply([Detection("Q", 0.30)], source="low.png", image_hash="h-low")
    assert r.pending and c.remaining["Q"] == 4
    assert len(c.pending) == 1
    assert c.confirm_pending(0) is True
    assert c.remaining["Q"] == 3


def test_manual_correct_and_click():
    c = CardCounter()
    assert c.click_decrement("10") is True
    assert c.remaining["10"] == 3
    c.set_remaining("10", 1)
    assert c.remaining["10"] == 1
    with pytest.raises(ValueError):
        c.set_remaining("10", 99)
    with pytest.raises(ValueError):
        c.set_remaining("10", -1)


def test_click_at_zero_does_not_go_negative():
    c = CardCounter()
    c.set_remaining("BJ", 0)
    assert c.click_decrement("BJ") is False
    assert c.remaining["BJ"] == 0


def test_reset():
    c = CardCounter()
    c.apply([Detection("2", 0.99)], source="x", image_hash="hx")
    c.reset()
    assert c.total_remaining() == 54
    # 重置后同一张图可以重新用于新一局
    r = c.apply([Detection("2", 0.99)], source="x", image_hash="hx")
    assert r.duplicate is False and c.remaining["2"] == 3


def test_save_load_roundtrip(tmp_path):
    c = CardCounter()
    c.apply([Detection("J", 0.95)], source="x", image_hash="hj")
    p = tmp_path / "game.json"
    c.save(p)
    c2 = CardCounter.load(p)
    assert c2.remaining["J"] == 3 and "hj" in c2.seen_hashes
