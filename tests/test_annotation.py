"""Task 5.1 第一步：标注规范测试（合成标注，只验结构和校验）。"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from tools.annotate_real import build_glyph
from vision.annotation import GlyphEntry, ImageAnnotation, validate_annotation


def _ann(glyphs):
    return ImageAnnotation(
        screenshot_id="test", filename="test.jpg", width=1179, height=544,
        sha256="0" * 64, game_id="game-test", holding_id="holding-test",
        group_id="hand-test", regions={"hand": [94, 321, 1050, 223]}, glyphs=glyphs,
    )


def test_joker_counts_separate_not_merged():
    ann = _ann([build_glyph("大王", joker_type="big", color="red"),
                build_glyph("小王", joker_type="small", color="black"),
                build_glyph("A")])
    assert ann.joker_counts() == {"big": 1, "small": 1}
    assert ann.hand_count() == 3
    assert ann.visibility_counts()["full"] == 3


def test_partial_and_invisible_counts():
    ann = _ann([build_glyph("大王", visibility="partial", joker_type="big", color="red", occlusion_reason="动画盖住"),
                build_glyph("A", visibility="invisible")])
    assert ann.visibility_counts() == {"full": 0, "partial": 1, "invisible": 1}


def test_glyph_without_center_cannot_be_training():
    g = GlyphEntry(rank="A", usable_for_training=True)
    ann = _ann([g])
    problems = validate_annotation(ann)
    assert any("可训练" in p for p in problems)


def test_joker_without_type_fails():
    ann = _ann([GlyphEntry(rank="大王")])
    assert validate_annotation(ann) != []


def test_non_joker_with_type_fails():
    ann = _ann([GlyphEntry(rank="A", joker_type="big")])
    assert validate_annotation(ann) != []


def test_region_out_of_image_fails():
    ann = _ann([build_glyph("A")])
    ann.regions = {"hand": [0, 0, 2000, 100]}
    assert validate_annotation(ann) != []


def test_valid_annotation_passes():
    ann = _ann([build_glyph("大王", joker_type="big", color="red"), build_glyph("A")])
    assert validate_annotation(ann) == []
