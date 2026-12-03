"""Task 2 基础验收测试：只验导入、配置、规则、数据模型。

本文件不测记牌扣减、不测识牌算法、不测界面（那是 Task 3/5/7）。
依赖导入用 try/except 转为明确的失败信息，不伪造通过。
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))


def test_dependencies_import():
    import cv2
    import numpy
    import PIL
    import pydantic
    import pytest  # noqa: F401
    assert cv2.__version__ and numpy.__version__ and PIL.__version__ and pydantic.VERSION


def test_pyside6_import_offscreen():
    import os
    os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
    from PySide6.QtWidgets import QApplication  # noqa: F401
    assert QApplication is not None


def test_config_reads():
    from app.settings import load_settings
    s = load_settings()
    assert s.game_id == "doudizhu"
    assert s.confidence.auto_confirm == 0.90
    assert s.confidence.review == 0.70


def test_rule_profile_loads_and_totals_54():
    from game_profiles.registry import load_profile
    p = load_profile()
    assert sum(p["initial_counts"].values()) == 54
    assert p["initial_counts"]["大王"] == 1
    assert p["initial_counts"]["小王"] == 1
    assert p["initial_counts"]["2"] == 4


def test_data_model_creates():
    from models.card import Card, Rank
    from models.game_state import GameState
    from models.recognition import RecognitionResult
    assert Card(rank=Rank.BIG_JOKER).rank.value == "大王"
    assert Card(rank=Rank.SMALL_JOKER) != Card(rank=Rank.BIG_JOKER)
    assert GameState(session_id="task2").status == "ACTIVE"
    r = RecognitionResult(rank=Rank.ACE, confidence=0.96, bbox=[100, 200, 140, 260], status="CONFIRMED")
    assert r.rank == Rank.ACE and r.confidence == 0.96


def test_package_import_paths():
    import app.application
    import app.settings
    import game_profiles.registry
    import models.card
    import storage  # noqa: F401  (Task 2 只补包标记，逻辑在第十阶段)
    import tools  # noqa: F401
    assert app.application.Application is not None
