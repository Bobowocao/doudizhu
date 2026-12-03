"""应用组装（Task 2 只做配置 + 规则的加载，不接记牌引擎）。

记牌引擎的接线在 Task 3，界面接线在 Task 7；这里提前把引擎
写进来会破坏按阶段验收的顺序，所以本文件目前只负责：
启动时加载 config.json 与 doudizhu.json，并校验牌数和。
"""
from __future__ import annotations

from pathlib import Path

from app.settings import AppSettings, load_settings
from game_profiles.registry import load_profile


class Application:
    def __init__(self, settings: AppSettings | None = None, profile: dict | None = None):
        self.settings = settings or load_settings()
        self.profile = profile or load_profile()

    @classmethod
    def create(cls, project_root: str | Path | None = None) -> "Application":
        root = Path(project_root) if project_root else Path(__file__).resolve().parents[1]
        return cls(settings=load_settings(root / "config.json"),
                   profile=load_profile(root / "game_profiles" / "doudizhu.json"))
