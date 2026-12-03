"""Step 2A 审核图集工具测试（合成数据，只验程序逻辑，不动原始 JSON）。"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from PIL import Image

from tools.vlm_review_atlas import (
    build_checklist_entry,
    build_correction_entry,
    crop_with_context,
    joker_coverage_full,
)


def test_crop_includes_full_box_and_context():
    img = Image.new("RGB", (200, 200), "white")
    crop, x0, y0, (bx, by, bw, bh) = crop_with_context(img, [100, 100, 20, 20])
    assert bw == 20 and bh == 20
    assert crop.width >= 120 and crop.height >= 120
    # 框完整在裁剪区内
    assert 0 <= bx and bx + bw <= crop.width
    assert 0 <= by and by + bh <= crop.height


def test_crop_clips_at_image_edge():
    img = Image.new("RGB", (200, 200), "white")
    crop, x0, y0, _ = crop_with_context(img, [190, 190, 10, 10])
    assert x0 >= 0 and y0 >= 0
    assert crop.width <= 200 and crop.height <= 200


def test_joker_coverage_rule():
    assert joker_coverage_full("大王", [100, 300, 30, 93]) is True
    assert joker_coverage_full("小王", [100, 300, 30, 20]) is False
    assert joker_coverage_full("A", [100, 300, 30, 20]) is None


def test_checklist_result_starts_unreviewed():
    entry = build_checklist_entry("photo-5", 1, {
        "entity_id": "e1", "hand_id": "h1", "zone": "hand", "rank": "A",
        "suit": "spade", "visibility": "full", "glyph_bbox": [100, 100, 30, 30],
        "review_status": "candidate",
    }, [])
    assert entry["review_result"] is None
    assert entry["corrected_bbox"] is None
    assert entry["current_status"] == "candidate"


def test_correction_entry_preserves_original():
    entry = build_correction_entry([100, 100, 30, 30], [98, 98, 34, 34], "框偏小，需扩框")
    assert entry["original_bbox"] == [100, 100, 30, 30]
    assert entry["corrected_bbox"] == [98, 98, 34, 34]
    assert entry["correction_reason"] == "框偏小，需扩框"
