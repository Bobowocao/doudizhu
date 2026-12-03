"""出牌事件数据模型（Task 2 只定结构，产生与撤销在 Task 6）。

每个确认事件必须有唯一 ID，重复导入相同事件不得重复扣牌。
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Optional

from models.card import Rank


@dataclass
class GameEvent:
    event_id: str
    ranks: list[Rank] = field(default_factory=list)
    source: str = ""
    snapshot_id: Optional[str] = None
    confirmed: bool = False
