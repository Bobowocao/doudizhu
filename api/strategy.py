"""AI 策略建议接口：本阶段只留接口，不实现建议。

以后接策略时，实现 StrategyAdvisor.suggest(remaining, ...) 并返回
建议文本；V1 的 main 与界面都不调用它，避免把“未实现”冒充成
“已实现”。调用方在拿到 NotImplementedError 时应如实提示用户。
"""
from __future__ import annotations

from typing import Protocol


class StrategyAdvisor(Protocol):
    def suggest(self, remaining: dict[str, int]) -> str:
        ...


def not_available(*args, **kwargs):
    raise NotImplementedError("AI 出牌建议不在 V1 范围内，接口已预留、功能未实现。")
