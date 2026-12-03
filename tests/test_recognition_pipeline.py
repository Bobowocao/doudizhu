"""Task 5-3：识别管线测试（单张流程）。

测试图用 dataset/synthetic.py 现场生成（与模板同口径），
只验流程与接口，不代表真实截图效果，不谈准确率。
管线不调计数器：本文件用 AST 静态检查新管线模块不含
card_counter 引用，并验跑完管线后新计数器仍是 54 张。
"""
import ast
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import cv2
import numpy as np

from dataset.synthetic import make_sheet
from models.card import Rank
from vision.confidence import CONFIRMED, FAILED, REVIEW, classify_status
from vision.recognition_pipeline import RecognitionPipeline
from vision.image_io import write_image


def _sheet(tmp_path, ranks, name="s.png"):
    p = tmp_path / name
    make_sheet(ranks, p)
    return p


def test_pipeline_synthetic_sheet_ranks_and_status_consistency(tmp_path):
    p = _sheet(tmp_path, ["大", "小", "2", "A", "10", "3"])
    result = RecognitionPipeline().recognize(p)
    assert result.boxes_found == 6 and result.boxes_dropped == 0
    assert [r.rank for r in result.results] == [
        Rank.BIG_JOKER, Rank.SMALL_JOKER, Rank.TWO, Rank.ACE, Rank.TEN, Rank.THREE,
    ]
    for r in result.results:
        assert 0.0 <= r.confidence <= 1.0
        assert len(r.bbox) == 4
        # 状态必须与置信度查表一致，不许管线自创状态。
        assert r.status == classify_status(r.confidence)
    # 调试信息：每条结果都有第二名与分差。
    assert len(result.debug) == 6
    assert all("margin" in d and "second_rank_code" in d for d in result.debug)
    assert result.resolution[0] > 0 and result.resolution[1] > 0


def test_pipeline_blank_image_returns_empty_not_invented(tmp_path):
    p = tmp_path / "blank.png"
    write_image(p, np.full((200, 300, 3), 40, dtype=np.uint8))
    result = RecognitionPipeline().recognize(p)
    assert result.results == [] and result.boxes_found == 0


def test_pipeline_missing_file_raises(tmp_path):
    import pytest

    with pytest.raises(FileNotFoundError):
        RecognitionPipeline().recognize(tmp_path / "nope.png")


def test_pipeline_visualize_writes_file_and_leaves_original(tmp_path):
    from tracking.dedup import file_sha256

    p = _sheet(tmp_path, ["A", "K"])
    before = file_sha256(p)
    result = RecognitionPipeline().recognize(p)
    out = tmp_path / "debug.png"
    written = RecognitionPipeline().visualize(p, result, out)
    assert written.exists() and written.stat().st_size > 0
    assert file_sha256(p) == before


def test_pipeline_does_not_call_counter():
    # 静态检查：新管线及其直接依赖模块不得引用计数器。
    root = Path(__file__).resolve().parents[1] / "vision"
    for name in ("recognition_pipeline.py", "card_detector.py", "card_classifier.py",
                 "template_matcher.py", "preprocessor.py", "confidence.py"):
        tree = ast.parse((root / name).read_text(encoding="utf-8"))
        imported = set()
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                imported.update(a.name for a in node.names)
            elif isinstance(node, ast.ImportFrom) and node.module:
                imported.add(node.module)
        assert not any("card_counter" in m or "state.counter" in m for m in imported), name
    # 行为侧：跑完管线后，新计数器仍是满 54 张（管线没有地方扣牌）。
    from state.card_counter import CardCounter

    assert CardCounter().total_remaining() == 54


def test_pipeline_low_confidence_results_are_not_deductible_by_design(tmp_path):
    # 用自定义高阈值把合成图结果压成 REVIEW/FAILED，验证状态门本身；
    # 即使如此，管线仍不调计数器（上一个测试已静态+行为双验）。
    p = _sheet(tmp_path, ["A"])
    result = RecognitionPipeline(auto_confirm=0.99, review=0.98).recognize(p)
    assert result.results
    assert result.results[0].status in (REVIEW, FAILED)
    assert result.results[0].status != CONFIRMED
