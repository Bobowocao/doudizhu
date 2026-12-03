"""规则配置注册表：规则只从 JSON 读，不在多个文件里重复写死牌数。

说明书 §5 验收：启动时加载配置；sum(initial_counts) != 54 时
必须报错、不能继续运行。Task 2 只做加载与校验，记牌引擎是 Task 3。
"""
from __future__ import annotations

import json
from pathlib import Path

DEFAULT_PROFILE_PATH = Path(__file__).resolve().parent / "doudizhu.json"


def load_profile(path: str | Path = DEFAULT_PROFILE_PATH) -> dict:
    path = Path(path)
    data = json.loads(path.read_text(encoding="utf-8"))
    ranks = data.get("ranks", [])
    counts = data.get("initial_counts", {})
    total = sum(counts.values())
    if total != 54:
        raise ValueError(f"规则配置牌数异常：sum(initial_counts)={total}，应为 54（文件：{path}）")
    if data.get("total_cards") not in (None, total):
        raise ValueError(f"规则配置 total_cards={data.get('total_cards')} 与牌数和 {total} 不一致")
    if set(ranks) != set(counts):
        raise ValueError("规则配置 ranks 与 initial_counts 的键不一致")
    if len(ranks) != 15:
        raise ValueError(f"规则配置应为 15 种点数，实际 {len(ranks)} 种")
    return data


def initial_counts(path: str | Path = DEFAULT_PROFILE_PATH) -> dict[str, int]:
    return dict(load_profile(path)["initial_counts"])
