"""Task 5-2：定位、模板匹配、分类测试。

测试图用 dataset/synthetic.py 现场生成（与模板同口径），
只验流程与接口：框能不能找到、点数对不对、分差有没有；
合成图结果不代表真实截图效果，不谈准确率。
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from dataset.synthetic import make_sheet
from models.card import Rank
from vision.card_classifier import CardClassifier, internal_to_rank
from vision.card_detector import CardDetector
from vision.preprocessor import preprocess_image
from vision.template_matcher import TemplateMatcher


def _sheet(tmp_path, ranks, name="s.png"):
    p = tmp_path / name
    make_sheet(ranks, p)
    return p


def test_detector_finds_boxes_sorted_by_x(tmp_path):
    r = preprocess_image(_sheet(tmp_path, ["2", "A", "K"]))
    boxes = CardDetector().detect(r.binary)
    assert len(boxes) == 3
    assert [b[0] for b in boxes] == sorted(b[0] for b in boxes)
    for x, y, w, h in boxes:
        assert 90 <= w <= 110 and 130 <= h <= 150


def test_detector_blank_image_returns_empty(tmp_path):
    import numpy as np
    from vision.image_io import write_image

    p = tmp_path / "blank.png"
    write_image(p, np.full((200, 300, 3), 40, dtype=np.uint8))
    r = preprocess_image(p)
    assert CardDetector().detect(r.binary) == []


def test_template_matcher_best_rank_and_clamping(tmp_path):
    r = preprocess_image(_sheet(tmp_path, ["A"]))
    boxes = CardDetector().detect(r.binary)
    assert len(boxes) == 1
    code, score = TemplateMatcher().match_card(r.gray, boxes[0])
    assert code == "A"
    assert 0.0 <= score <= 1.0 and score >= 0.80


def test_classifier_ranks_and_margin(tmp_path):
    r = preprocess_image(_sheet(tmp_path, ["大", "小", "10"]))
    boxes = CardDetector().detect(r.binary)
    results = [CardClassifier().classify(r.gray, b) for b in boxes]
    assert [c.rank for c in results] == [Rank.BIG_JOKER, Rank.SMALL_JOKER, Rank.TEN]
    for c in results:
        assert 0.0 <= c.confidence <= 1.0
        assert c.margin >= 0.0
        assert c.second_rank_code is not None and c.second_rank_code != c.best_rank_code


def test_internal_to_rank_mapping():
    assert internal_to_rank("BJ") == Rank.BIG_JOKER
    assert internal_to_rank("SJ") == Rank.SMALL_JOKER
    assert internal_to_rank("2") == Rank.TWO
    assert internal_to_rank("10") == Rank.TEN
    assert internal_to_rank("XX") is None
    assert internal_to_rank(None) is None
