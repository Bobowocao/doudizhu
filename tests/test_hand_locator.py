"""Task 5.1 第一步：手牌定位器测试（合成分数曲线，只验定位逻辑）。

所有分数曲线均为人工合成的峰列，不代表真实模板分数；
真实截图调试见 output/reports/task51_step1_20261103.md，
合成测试与真实调试分别报告，不混算。
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from vision.hand_locator import (
    HandLocator,
    LocatorConfig,
    Peak,
    find_peaks,
)


def _locator():
    return HandLocator(config=LocatorConfig.from_json())


def _peaks(xs, score=1.0):
    return [Peak(x=float(x), raw_score=score, index=i) for i, x in enumerate(xs)]


def test_reliable_regular_peaks():
    loc = _locator()
    # 间距 55，残差 0，全部正常
    xs = [150 + 55 * i for i in range(8)]
    g = loc.locate_peaks(_peaks(xs), zone_x0=94, zone_x1=1144, image_width=1179)
    assert g.status == "RELIABLE"
    assert len(g.peaks) == 8
    assert abs(g.pitch_estimate - 55.0) < 1e-6
    assert g.reason_codes == []


def test_gap_abnormal_goes_review_not_filled():
    loc = _locator()
    # 中间漏一个峰：gap 110 约等于 2 倍间距，必须 REVIEW，不补峰
    xs = [150, 205, 260, 370, 425]
    g = loc.locate_peaks(_peaks(xs), zone_x0=94, zone_x1=1144, image_width=1179)
    assert g.status == "REVIEW"
    assert "GAP" in g.reason_codes
    assert len(g.peaks) == 5  # 不补峰，峰数不变


def test_duplicate_peak_goes_review():
    loc = _locator()
    xs = [150, 175, 205, 260, 315]  # 前两个峰只差 25，远小于 0.5*55
    g = loc.locate_peaks(_peaks(xs), zone_x0=94, zone_x1=1144, image_width=1179)
    assert g.status == "REVIEW"
    assert "GAP" in g.reason_codes


def test_fit_residual_large_goes_review():
    loc = _locator()
    # 峰位置抖动大，最大残差超过 0.25p
    xs = [150, 210, 250, 330, 380]
    g = loc.locate_peaks(_peaks(xs), zone_x0=94, zone_x1=1144, image_width=1179)
    assert g.status == "REVIEW"
    assert "FIT" in g.reason_codes or "GAP" in g.reason_codes


def test_empty_and_too_many_go_review():
    loc = _locator()
    assert loc.locate_peaks([], zone_x0=94, zone_x1=1144, image_width=1179).status == "REVIEW"
    xs = [100 + 40 * i for i in range(21)]
    g = loc.locate_peaks(_peaks(xs), zone_x0=0, zone_x1=1179, image_width=1179)
    assert g.status == "REVIEW"
    assert "COUNT" in g.reason_codes


def test_small_group_goes_review():
    # 1~2 张不能只靠自己估计间距，一律 REVIEW，避免硬算
    loc = _locator()
    g = loc.locate_peaks(_peaks([150, 205]), zone_x0=94, zone_x1=1144, image_width=1179)
    assert g.status == "REVIEW"


def test_last_card_included_not_plus_one():
    # 峰数就是牌数：8 个峰就是 8 张牌，不加 1
    loc = _locator()
    xs = [150 + 55 * i for i in range(8)]
    g = loc.locate_peaks(_peaks(xs), zone_x0=94, zone_x1=1144, image_width=1179)
    assert len(g.peaks) == 8
    assert g.peaks[-1].x == xs[-1]


def test_find_peaks_nms_keeps_highest():
    scores = [0.0] * 200
    scores[100] = 0.9
    scores[105] = 0.5  # 5 像素内，分数低的应被合并掉
    scores[160] = 0.8
    peaks = find_peaks(scores, min_score=0.1, min_dist=20.0)
    assert [int(p.x) for p in peaks] == [100, 160]


def test_locator_config_version_matches_json():
    cfg = LocatorConfig.from_json()
    assert cfg.version == "locator-v0.1.0"
    assert cfg.normal_gap_low_frac == 0.75
    assert cfg.normal_gap_high_frac == 1.25
    assert cfg.max_residual_frac == 0.25
    assert cfg.rms_residual_frac == 0.15
    assert cfg.max_residual_px_at_1179 == 15.0


def test_locate_from_scores_ignores_outside_zone():
    # 分区外的高分峰（例如左右木纹）不得计入峰数
    scores = [0.0] * 500
    scores[10] = 0.9  # 区外左木纹
    for x in (150, 205, 260, 315, 370, 425):
        scores[x] = 0.9
    scores[290] = 0.9  # 区外右木纹
    loc = _locator()
    g = loc.locate_from_scores(scores, min_score=0.1, zone_x0=94, zone_x1=280, image_width=1179)
    # 区内只有 150、205、260 三个峰（315、370、425 在区外被切掉），
    # 本测试只断言区外峰未计入峰数和峰范围，不断言状态；
    # 状态由门限决定（末峰加牌宽超出本测试用的小分区，会进 REVIEW，
    # 这是边缘门在起作用，不是区外峰泄漏）
    assert all(94 <= p.x <= 280 for p in g.peaks)
    assert len(g.peaks) == 3


def test_peak_raw_score_not_probability():
    # 定位器只保存原始分数，不转概率；Peak 字段名就是 raw_score
    p = Peak(x=150.0, raw_score=0.42)
    assert p.raw_score == 0.42
    assert "confidence" not in p.to_dict()
