"""应用配置（说明书 §2：配置文件 JSON，Task 2）。

用 Pydantic 校验 config.json：阈值必须满足
auto_confirm > review，否则启动就报错，不等到识别时才发现。
"""
from __future__ import annotations

import json
from pathlib import Path

from pydantic import BaseModel, Field, model_validator


class ConfidenceSettings(BaseModel):
    auto_confirm: float = 0.90
    review: float = 0.70


class OutputSettings(BaseModel):
    debug_dir: str = "output/debug"
    failed_dir: str = "dataset/failed"
    reports_dir: str = "output/reports"
    templates_dir: str = "dataset/templates"


class AppSettings(BaseModel):
    game_id: str = "doudizhu"
    confidence: ConfidenceSettings = Field(default_factory=ConfidenceSettings)
    image_formats: list[str] = Field(default_factory=lambda: ["png", "jpg", "jpeg", "webp"])
    output: OutputSettings = Field(default_factory=OutputSettings)

    @model_validator(mode="after")
    def _check_thresholds(self):
        if not self.confidence.auto_confirm > self.confidence.review:
            raise ValueError("auto_confirm 阈值必须大于 review 阈值")
        return self


def load_settings(path: str | Path | None = None) -> AppSettings:
    if path is None:
        path = Path(__file__).resolve().parents[1] / "config.json"
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    return AppSettings(**data)
