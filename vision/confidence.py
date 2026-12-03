"""Task 5 置信度与状态（说明书 §8.3 阈值，配置可改）。

置信度定义（必须先说清，否则数字会被误读成准确率）：
- 置信度 = 模板匹配的归一化互相关最高分，钳到 0~1；
  它只是“这块区域和哪个模板最像、像到什么程度”，不是概率，
  更不是真实截图上的识别准确率。
- 状态只由置信度查表得到，阈值默认从 config.json 读
  （auto_confirm 0.90、review 0.70），调用方可传参覆盖；
  阈值改动不写回任何旧文件。

边界（用户 Task 5 明确要求）：
- 本模块只给新识别管线用，不改旧计数器 state/counter.py
  的 0.60 阈值，不改旧可视化 vision/visualize.py 的 0.60 分色；
  旧路和新路的阈值暂时并存，不提前统一。
- 状态不等于扣牌：只有 CONFIRMED 是以后可进自动确认候选，
  REVIEW 需人工复核，FAILED 不得扣牌；而且本阶段管线根本
  不调用计数器，所以任何状态在本阶段都不会扣牌。
"""
from __future__ import annotations

import math
from typing import Optional

CONFIRMED = "CONFIRMED"
REVIEW = "REVIEW"
FAILED = "FAILED"


def thresholds_from_config() -> tuple[float, float]:
    """从 config.json 读 (auto_confirm, review)；读不到用说明书默认值。"""
    try:
        from app.settings import load_settings

        s = load_settings()
        return float(s.confidence.auto_confirm), float(s.confidence.review)
    except Exception:
        return 0.90, 0.70


def classify_status(
    confidence: float,
    auto_confirm: Optional[float] = None,
    review: Optional[float] = None,
) -> str:
    """置信度 → 状态：>=auto_confirm 为 CONFIRMED，>=review 为 REVIEW，否则 FAILED。"""
    if auto_confirm is None or review is None:
        default_auto, default_review = thresholds_from_config()
        auto_confirm = default_auto if auto_confirm is None else auto_confirm
        review = default_review if review is None else review
    conf = float(confidence)
    if not math.isfinite(conf):
        return FAILED
    conf = max(0.0, min(1.0, conf))
    if conf >= auto_confirm:
        return CONFIRMED
    if conf >= review:
        return REVIEW
    return FAILED


def can_auto_confirm(status: str) -> bool:
    """只有 CONFIRMED 才是以后自动确认的候选；REVIEW/FAILED 都不行。"""
    return status == CONFIRMED
