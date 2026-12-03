"""Task 5.1 第一步：手牌定位器（vision/hand_locator.py）。

定位器只做一件事：给定一条沿 x 方向的分数曲线，
找出牌点峰的位置，并判断这组峰是否可靠。
它不认点数、不做模板匹配、不调计数器、不扣牌。

分数曲线的来源（重要区分）：
- 第一步的分数曲线可以是任何 1D 分数，例如模板匹配分数
  （第二步才有）或暗/红像素密度（第一步调试用的占位分数）。
- 占位分数不是识别分数，不能解释为识别正确概率；
  占位分数下的定位结果只能进调试报告，不能当成识别准确率。
- 定位器输出的 peak_score 是原始分数（raw score），
  不是校准后的置信度；calibrated_confidence 在第一步
  里还没有定义，任何地方不得把 peak_score 当成概率。

可靠性判断（第二轮设计方案，门限版本 locator-v0.1.0）：
- 门限全部是第一轮实验默认门限，见同目录
  locator_thresholds_v0.1.0.json；调整门限必须走版本化流程，
  并用未参与标定的独立牌局重新验证，不能为通过当前测试
  而随意放宽。
- 只要任一门限不通过，整组进 REVIEW，组里没有任何一个峰
  能单独输出为可靠定位；宁可定位失败，也不能强行拟合牌数。
- 末张牌已经包含在峰数里，峰数就是牌数，不加 1，不重复计。
- 异常间距不补峰：gap 疑似漏峰时只标不确定，不自动插入峰。

置信度定义（正式实施约束，2026-11-03）：
- 原始模板匹配分数、第二名分数、分差、校准后的置信度、
  最终状态必须分开保存；本文件只保存原始分数和状态，
  第二名分数、分差、校准置信度是第二步模板匹配的字段，
  不在本文件里用原始分数冒充。
- 现有 0.90 / 0.70 阈值暂时不改，且必须标注为工程门限，
  不能宣称代表 90% 或 70% 的正确概率；本文件不引用
  这两个阈值做定位判断，定位判断只用门限文件里的门限。
"""
from __future__ import annotations

import json
import math
from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional

LOCATOR_VERSION = "locator-v0.1.0"
THRESHOLDS_FILE = Path(__file__).parent / "locator_thresholds_v0.1.0.json"

# 门限原因码：整组 REVIEW 时必须附上，方便复核时定位到哪一门。
REASON_COUNT = "COUNT"
REASON_SCORE = "SCORE"
REASON_GAP = "GAP"
REASON_FIT = "FIT"
REASON_AGREEMENT = "AGREEMENT"
REASON_EDGE = "EDGE"
REASON_WEAK_PEAK = "WEAK_PEAK"

STATUS_RELIABLE = "RELIABLE"
STATUS_REVIEW = "REVIEW"


@dataclass
class LocatorConfig:
    """定位器门限配置，版本化；默认值从门限 JSON 读，不硬编码在逻辑里。"""

    version: str = LOCATOR_VERSION
    normal_gap_low_frac: float = 0.75
    normal_gap_high_frac: float = 1.25
    duplicate_gap_frac: float = 0.5
    borderline_gap_low_frac: float = 0.5
    borderline_gap_high_frac: float = 1.75
    missed_gap_low_frac: float = 1.75
    missed_gap_high_frac: float = 2.25
    max_residual_frac: float = 0.25
    rms_residual_frac: float = 0.15
    max_residual_px_at_1179: float = 15.0
    edge_tolerance_px_at_1179: float = 20.0
    median_fit_agreement_frac: float = 0.15
    min_nms_frac: float = 0.5
    max_cards: int = 20

    @classmethod
    def from_json(cls, path: str | Path | None = None) -> "LocatorConfig":
        """从门限 JSON 读配置；JSON 版本与代码版本不一致时报错，不静默混用。"""
        data = json.loads(Path(path or THRESHOLDS_FILE).read_text(encoding="utf-8"))
        if data.get("version") != LOCATOR_VERSION:
            raise ValueError(
                f"门限文件版本 {data.get('version')} 与定位器版本 {LOCATOR_VERSION} 不一致，"
                "请先走版本化流程再使用"
            )
        t = data["thresholds"]
        return cls(
            version=data["version"],
            normal_gap_low_frac=t["normal_gap_low_frac"],
            normal_gap_high_frac=t["normal_gap_high_frac"],
            duplicate_gap_frac=t["duplicate_gap_frac"],
            borderline_gap_low_frac=t["borderline_gap_low_frac"],
            borderline_gap_high_frac=t["borderline_gap_high_frac"],
            missed_gap_low_frac=t["missed_gap_low_frac"],
            missed_gap_high_frac=t["missed_gap_high_frac"],
            max_residual_frac=t["max_residual_frac"],
            rms_residual_frac=t["rms_residual_frac"],
            max_residual_px_at_1179=t["max_residual_px_at_1179"],
            edge_tolerance_px_at_1179=t["edge_tolerance_px_at_1179"],
            median_fit_agreement_frac=t["median_fit_agreement_frac"],
            min_nms_frac=t["min_nms_frac"],
            max_cards=t["max_cards"],
        )

    def to_dict(self) -> dict:
        return {
            "version": self.version,
            "normal_gap_low_frac": self.normal_gap_low_frac,
            "normal_gap_high_frac": self.normal_gap_high_frac,
            "duplicate_gap_frac": self.duplicate_gap_frac,
            "borderline_gap_low_frac": self.borderline_gap_low_frac,
            "borderline_gap_high_frac": self.borderline_gap_high_frac,
            "missed_gap_low_frac": self.missed_gap_low_frac,
            "missed_gap_high_frac": self.missed_gap_high_frac,
            "max_residual_frac": self.max_residual_frac,
            "rms_residual_frac": self.rms_residual_frac,
            "max_residual_px_at_1179": self.max_residual_px_at_1179,
            "edge_tolerance_px_at_1179": self.edge_tolerance_px_at_1179,
            "median_fit_agreement_frac": self.median_fit_agreement_frac,
            "min_nms_frac": self.min_nms_frac,
            "max_cards": self.max_cards,
        }

    def scaled_px(self, px_at_1179: float, image_width: int) -> float:
        """把 1179 宽下的像素门限按图片宽度缩放。"""
        return px_at_1179 * image_width / 1179.0


@dataclass
class Peak:
    """一个候选峰：x 为原图像素坐标，raw_score 为原始分数（不是概率）。"""

    x: float
    raw_score: float
    index: int = 0

    def to_dict(self) -> dict:
        return {"x": self.x, "raw_score": self.raw_score, "index": self.index}


@dataclass
class LocatedGroup:
    """一组定位结果：可靠时 peaks 可进入点数识别，否则整组 REVIEW。"""

    status: str  # RELIABLE / REVIEW
    peaks: list[Peak] = field(default_factory=list)
    reason_codes: list[str] = field(default_factory=list)
    pitch_estimate: Optional[float] = None
    fit_intercept: Optional[float] = None
    fit_slope: Optional[float] = None
    max_residual: Optional[float] = None
    rms_residual: Optional[float] = None
    locator_version: str = LOCATOR_VERSION
    score_kind: str = ""  # 例如 template / dark_red_density_placeholder，必须写明来源

    def to_dict(self) -> dict:
        return {
            "status": self.status,
            "peaks": [p.to_dict() for p in self.peaks],
            "reason_codes": list(self.reason_codes),
            "pitch_estimate": self.pitch_estimate,
            "fit_intercept": self.fit_intercept,
            "fit_slope": self.fit_slope,
            "max_residual": self.max_residual,
            "rms_residual": self.rms_residual,
            "locator_version": self.locator_version,
            "score_kind": self.score_kind,
        }


def _median(values: list[float]) -> Optional[float]:
    if not values:
        return None
    s = sorted(values)
    n = len(s)
    mid = n // 2
    if n % 2 == 1:
        return s[mid]
    return (s[mid - 1] + s[mid]) / 2.0


def _linear_fit(xs: list[float]) -> tuple[float, float, float, float]:
    """对峰序号 0..n-1 拟合 x = a + p*i，返回 (a, p, max_residual, rms_residual)。"""
    n = len(xs)
    if n < 2:
        return (xs[0] if xs else 0.0, 0.0, 0.0, 0.0)
    # 最小二乘：i 均值、x 均值
    i_mean = (n - 1) / 2.0
    x_mean = sum(xs) / n
    num = sum((i - i_mean) * (x - x_mean) for i, x in enumerate(xs))
    den = sum((i - i_mean) ** 2 for i in range(n))
    slope = num / den if den else 0.0
    intercept = x_mean - slope * i_mean
    residuals = [abs(x - (intercept + slope * i)) for i, x in enumerate(xs)]
    max_res = max(residuals) if residuals else 0.0
    rms_res = math.sqrt(sum(r * r for r in residuals) / len(residuals)) if residuals else 0.0
    return (intercept, slope, max_res, rms_res)


def find_peaks(scores: list[float], min_score: float, min_dist: float) -> list[Peak]:
    """在 1D 分数曲线上找局部极大值峰，min_dist 内只留分数最高的峰。

    scores 的下标就是 x（像素列号）；调用方负责把下标换算成原图 x。
    min_score 是分数底线，低于底线的峰直接剔除，不许为凑数降低底线。
    """
    peaks: list[Peak] = []
    for i in range(1, len(scores) - 1):
        if scores[i] >= scores[i - 1] and scores[i] > scores[i + 1] and scores[i] >= min_score:
            if peaks and i - peaks[-1].x < min_dist:
                if scores[i] > peaks[-1].raw_score:
                    peaks[-1] = Peak(x=float(i), raw_score=float(scores[i]), index=len(peaks) - 1)
                continue
            peaks.append(Peak(x=float(i), raw_score=float(scores[i]), index=len(peaks)))
    return peaks


def dark_red_density_scores(band_bgr) -> list[float]:
    """调试用占位分数：牌点带里暗像素或红像素的列占比。

    仅用于第一步调试，说明简单分数为什么不够用；
    它不是模板匹配分数，不能解释为识别正确概率，
    占位分数下的定位结果只能进调试报告，不能当成识别准确率。
    band_bgr 为 OpenCV BGR 数组（y, x, 3），返回每列分数（0~1）。
    """
    import numpy as np

    b = band_bgr[:, :, 0].astype(int)
    g = band_bgr[:, :, 1].astype(int)
    r = band_bgr[:, :, 2].astype(int)
    gray = (b + g + r) // 3
    dark = gray < 160
    red = (r > 140) & (r - g > 30) & (r - b > 30)
    mask = dark | red
    scores = mask.mean(axis=0).astype(float)
    # 5 列平滑，避免单列噪声出峰
    kernel = np.ones(5) / 5.0
    scores = np.convolve(scores, kernel, mode="same")
    return scores.tolist()


class HandLocator:
    """手牌定位器：输入候选峰，输出整组可靠性判断。"""

    def __init__(self, config: Optional[LocatorConfig] = None) -> None:
        self.config = config if config is not None else LocatorConfig.from_json()

    def locate_peaks(
        self,
        peaks: list[Peak],
        zone_x0: float,
        zone_x1: float,
        image_width: int,
        card_width_estimate: float = 110.0,
        score_kind: str = "",
    ) -> LocatedGroup:
        """判断一组候选峰是否可靠。

        peaks 必须已按 x 升序排列；zone_x0 / zone_x1 为分区像素范围；
        card_width_estimate 为单张牌全宽估计（仅用于边缘校验，
        不用于生成 visible_bbox，visible_bbox 必须从实测边算）。
        """
        cfg = self.config
        reasons: list[str] = []
        xs = sorted(p.x for p in peaks)
        # 数量门
        if len(xs) == 0 or len(xs) > cfg.max_cards:
            reasons.append(REASON_COUNT)
            return LocatedGroup(status=STATUS_REVIEW, peaks=[Peak(x=x, raw_score=0.0, index=i) for i, x in enumerate(xs)],
                                reason_codes=reasons, locator_version=cfg.version, score_kind=score_kind)
        # 间距估计：中位数 gap 与拟合斜率
        gaps = [xs[i + 1] - xs[i] for i in range(len(xs) - 1)]
        median_gap = _median(gaps) if gaps else None
        intercept, slope, max_res, rms_res = _linear_fit(xs)
        pitch = median_gap if median_gap is not None else slope
        # 小组（1~2 张）不能只靠自己估计间距：没有 gap 或只有一个 gap 时，
        # 中位数和拟合都不可靠，必须走 REVIEW，除非调用方提供了
        # 可靠的外部间距并在 debug 里记明；本函数不接受外部间距，
        # 所以小组一律 REVIEW，避免用不可靠的间距硬算。
        if len(xs) <= 2:
            reasons.append(REASON_FIT)
            return LocatedGroup(status=STATUS_REVIEW,
                                peaks=[Peak(x=x, raw_score=0.0, index=i) for i, x in enumerate(xs)],
                                reason_codes=reasons, pitch_estimate=pitch, fit_intercept=intercept,
                                fit_slope=slope, max_residual=max_res, rms_residual=rms_res,
                                locator_version=cfg.version, score_kind=score_kind)
        # 间距门：任一 gap 出正常范围，且不是可合并的重复峰，就 REVIEW
        assert pitch is not None and pitch > 0
        for g in gaps:
            if g < cfg.duplicate_gap_frac * pitch:
                # 重复峰应在 find_peaks 阶段已合并；这里出现说明
                # 候选峰本身有问题，整组 REVIEW，不静默合并。
                reasons.append(REASON_GAP)
                break
            if not (cfg.normal_gap_low_frac * pitch <= g <= cfg.normal_gap_high_frac * pitch):
                reasons.append(REASON_GAP)
                break
        # 拟合门
        max_res_cap = min(cfg.max_residual_frac * pitch, cfg.scaled_px(cfg.max_residual_px_at_1179, image_width))
        if max_res > max_res_cap or rms_res > cfg.rms_residual_frac * pitch:
            reasons.append(REASON_FIT)
        # 一致门：中位数与拟合斜率相差过大
        if slope > 0 and abs(median_gap - slope) / slope > cfg.median_fit_agreement_frac:
            reasons.append(REASON_AGREEMENT)
        # 边缘门
        tol = cfg.scaled_px(cfg.edge_tolerance_px_at_1179, image_width)
        if xs[0] < zone_x0 - tol or xs[-1] + card_width_estimate > zone_x1 + tol:
            reasons.append(REASON_EDGE)
        # 弱峰门：原始分数远低于组内峰分数中位数时，组不能可靠
        # （调用方传入的 peaks 若 raw_score 全为 0，则跳过此门，
        #  因为此时分数信息缺失，不能用 0 误判弱峰；分数缺失
        #  本身应在 score_kind 里写明。）
        raw_scores = [p.raw_score for p in peaks if p.raw_score > 0]
        if raw_scores:
            med_score = _median(raw_scores)
            if med_score is not None and any(s < med_score - 0.2 for s in raw_scores):
                reasons.append(REASON_WEAK_PEAK)
        if reasons:
            return LocatedGroup(status=STATUS_REVIEW,
                                peaks=[Peak(x=x, raw_score=0.0, index=i) for i, x in enumerate(xs)],
                                reason_codes=reasons, pitch_estimate=pitch, fit_intercept=intercept,
                                fit_slope=slope, max_residual=max_res, rms_residual=rms_res,
                                locator_version=cfg.version, score_kind=score_kind)
        # 全部门限通过，才输出可靠峰（保留原始分数，不转概率）
        ordered = sorted(peaks, key=lambda p: p.x)
        for i, p in enumerate(ordered):
            p.index = i
        return LocatedGroup(status=STATUS_RELIABLE, peaks=ordered, reason_codes=[],
                            pitch_estimate=pitch, fit_intercept=intercept, fit_slope=slope,
                            max_residual=max_res, rms_residual=rms_res,
                            locator_version=cfg.version, score_kind=score_kind)

    def locate_from_scores(
        self,
        scores: list[float],
        min_score: float,
        zone_x0: float,
        zone_x1: float,
        image_width: int,
        card_width_estimate: float = 110.0,
        score_kind: str = "",
    ) -> LocatedGroup:
        """从分数曲线找峰再判断可靠性；min_dist 用 0.5 倍初始间距估计。

        分区外分数先切掉：只在 [zone_x0, zone_x1] 内找峰，
        分区外的木纹、按钮峰不计入峰数、不参与间距估计；
        分区内的木纹峰（例如手牌区左右边缘的木纹边）仍会进入
        候选峰，靠门限判为 REVIEW，这是占位分数的局限，
        不是靠分区就能排除的，必须等模板分数（第二步）来区分。
        初始间距估计用候选峰间距中位数的一次迭代：先用较小的
        min_dist（20 像素）找候选峰，估计间距后，再用
        0.5 倍估计间距重做非极大抑制；这样 min_dist 不是写死的
        40 像素，而是随数据自适应。
        """
        x0 = int(round(zone_x0))
        x1 = int(round(zone_x1))
        zone_scores = scores[x0:x1 + 1]
        # 第一遍：小距离找候选峰（下标为区内偏移，需加回 x0）
        cand = find_peaks(zone_scores, min_score=min_score, min_dist=20.0)
        cand = [Peak(x=p.x + x0, raw_score=p.raw_score, index=p.index) for p in cand]
        cand_xs = sorted(p.x for p in cand)
        if len(cand_xs) >= 2:
            gaps = [cand_xs[i + 1] - cand_xs[i] for i in range(len(cand_xs) - 1)]
            med = _median(gaps)
            if med is not None and med > 0:
                min_dist = self.config.min_nms_frac * med
                cand2 = find_peaks(zone_scores, min_score=min_score, min_dist=min_dist)
                cand = [Peak(x=p.x + x0, raw_score=p.raw_score, index=p.index) for p in cand2]
        return self.locate_peaks(cand, zone_x0, zone_x1, image_width, card_width_estimate, score_kind)
