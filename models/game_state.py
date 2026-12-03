"""统一游戏状态数据模型（说明书 §10 的字段，Task 2 只定结构）。

真正的状态管理（更新版本号、保存事件、撤销）在 Task 7 阶段的
state/state_manager.py 里做；这里不写业务逻辑。
"""
from __future__ import annotations

from dataclasses import dataclass, field


@dataclass
class GameState:
    game_id: str = "doudizhu"
    session_id: str = ""
    remaining_cards: dict[str, int] = field(default_factory=dict)
    played_cards: dict[str, int] = field(default_factory=dict)
    events: list = field(default_factory=list)
    snapshot_version: int = 0
    status: str = "ACTIVE"
