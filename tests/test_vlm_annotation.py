"""Task 5.1 第二步A：视觉标注校验与保存测试（合成数据，只验程序逻辑）。

本测试不生成模板库、不算模板分数、不改定位器和门限、
不接点数识别管线、不接自动扣牌；只验校验、保存分离、
可视化不改原图、统计分层。
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from vision.vlm_annotation import (
    ImageVLMAnnotation,
    NegativeSample,
    VLMInstance,
    build_validated,
    validate_image,
)


def _inst(entity="test-01", rank="A", suit="spade", bbox=None, review="candidate", visibility="full"):
    return VLMInstance(
        game_id="game-test", image_id="test", hand_id="hand-test", entity_id=entity,
        rank=rank, suit=suit, visibility=visibility, glyph_bbox=bbox or [100, 100, 30, 30],
        model_confidence=None, review_status=review, zone="hand",
    )


def _ann(instances, negatives=None):
    return ImageVLMAnnotation(
        image_id="test", filename="test.jpg", width=1179, height=544,
        sha256="a" * 64, game_id="game-test", instances=instances, negatives=negatives or [],
    )


def test_bbox_out_of_bounds_fails():
    ann = _ann([_inst(bbox=[1100, 500, 200, 100])])
    v = validate_image(ann, expected_sha256="a" * 64)
    assert v["coordinate_failures"] == 1
    assert any("越界" in e for e in v["per_instance"]["test-01"])


def test_bbox_size_abnormal_fails_for_glyph():
    ann = _ann([_inst(bbox=[100, 100, 5, 5])])
    v = validate_image(ann, expected_sha256="a" * 64)
    assert v["coordinate_failures"] == 1


def test_negative_wide_or_narrow_is_not_glyph_size_error():
    # 按钮宽 140、背面牌组宽 300、牌边窄 5、高 180，都是负样本的正常形状，
    # 不得用牌点尺寸门限误判为异常。
    ann = _ann([_inst()], negatives=[
        NegativeSample(category="button", bbox=[200, 200, 140, 60]),
        NegativeSample(category="card_back", bbox=[550, 10, 300, 75]),
        NegativeSample(category="card_edge", bbox=[140, 320, 5, 180]),
    ])
    v = validate_image(ann, expected_sha256="a" * 64)
    assert v["negative_errors"] == []


def test_missing_field_fails():
    inst = _inst(rank="", suit="")
    ann = _ann([inst])
    v = validate_image(ann, expected_sha256="a" * 64)
    assert v["coordinate_failures"] == 1
    assert any("点数" in e or "花色" in e for e in v["per_instance"]["test-01"])


def test_duplicate_entity_and_iou_fail():
    ann = _ann([_inst(entity="dup-01", bbox=[100, 100, 30, 30]),
                _inst(entity="dup-01", bbox=[200, 100, 30, 30]),
                _inst(entity="dup-02", bbox=[102, 102, 30, 30])])
    v = validate_image(ann, expected_sha256="a" * 64)
    assert any("重复" in e for errs in v["per_instance"].values() for e in errs)


def test_hash_mismatch_fails():
    ann = _ann([_inst()])
    v = validate_image(ann, expected_sha256="b" * 64)
    assert v["hash_errors"] != []


def test_joker_incomplete_strip_fails():
    ann = _ann([_inst(entity="joker-01", rank="大王", suit="none", bbox=[100, 320, 30, 20])])
    v = validate_image(ann, expected_sha256="a" * 64)
    assert v["coordinate_failures"] == 1
    assert any("大小王" in e for e in v["per_instance"]["joker-01"])


def test_partial_without_review_fails():
    ann = _ann([_inst(visibility="partial", review="candidate")])
    v = validate_image(ann, expected_sha256="a" * 64)
    assert v["coordinate_failures"] == 1


def test_validated_does_not_silently_change_bbox_or_rank():
    ann = _ann([_inst(bbox=[1100, 500, 200, 100])])
    v = validate_image(ann, expected_sha256="a" * 64)
    validated = build_validated(ann, v)
    inst = validated["instances"][0]
    # 原框和原点数未改，只加 validation_errors 和状态升级
    assert inst["glyph_bbox"] == [1100, 500, 200, 100]
    assert inst["rank"] == "A"
    assert inst["validation_errors"] != []
    assert inst["review_status"] == "REVIEW"


def test_model_confidence_none_is_allowed_not_probability():
    # 模型未返回分数时记为 None，不得编造一个分数冒充概率
    inst = _inst()
    assert inst.model_confidence is None
    ann = _ann([inst])
    v = validate_image(ann, expected_sha256="a" * 64)
    assert v["coordinate_failures"] == 0


def test_joker_counts_separate_in_stats():
    from vision.vlm_annotation import stats_for_image
    ann = _ann([_inst(entity="big-01", rank="大王", suit="none"),
                _inst(entity="small-01", rank="小王", suit="none")])
    v = validate_image(ann, expected_sha256="a" * 64)
    s = stats_for_image(ann, v)
    assert s["joker_big_count"] == 1
    assert s["joker_small_count"] == 1
