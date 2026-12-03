"""Task 5-1：预处理与置信度测试。

预处理测试图是现场生成的纯色/合成图，仅验读图与分辨率报告；
置信度测试只验查表逻辑，不含任何识别准确率断言。
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import cv2
import numpy as np
import pytest

from vision.confidence import CONFIRMED, FAILED, REVIEW, can_auto_confirm, classify_status
from vision.preprocessor import preprocess_image
from vision.image_io import write_image


def test_preprocess_reports_resolution_and_binary(tmp_path):
    p = tmp_path / "img.png"
    write_image(p, np.full((120, 200, 3), 255, dtype=np.uint8))
    r = preprocess_image(p)
    assert r.resolution == (200, 120)
    assert r.gray.shape == (120, 200)
    assert r.binary.shape == (120, 200)


def test_preprocess_missing_file_raises(tmp_path):
    with pytest.raises(FileNotFoundError):
        preprocess_image(tmp_path / "nope.png")


def test_confidence_status_boundaries():
    # 边界值本身要进上一档：0.90 是 CONFIRMED，0.70 是 REVIEW。
    assert classify_status(0.90) == CONFIRMED
    assert classify_status(0.95) == CONFIRMED
    assert classify_status(0.89) == REVIEW
    assert classify_status(0.70) == REVIEW
    assert classify_status(0.69) == FAILED
    assert classify_status(0.0) == FAILED
    # 负分/超 1 分先钳到 0~1 再查表。
    assert classify_status(-0.5) == FAILED
    assert classify_status(1.5) == CONFIRMED


def test_confidence_custom_thresholds_and_auto_confirm_gate():
    assert classify_status(0.80, auto_confirm=0.85, review=0.60) == REVIEW
    assert classify_status(0.86, auto_confirm=0.85, review=0.60) == CONFIRMED
    assert can_auto_confirm(CONFIRMED) is True
    assert can_auto_confirm(REVIEW) is False
    assert can_auto_confirm(FAILED) is False


def test_old_counter_threshold_untouched():
    # 新阈值只在新管线里，旧计数器仍是 0.60；本测试只读不改旧文件。
    from state.counter import DEFAULT_CONFIDENCE_THRESHOLD

    assert DEFAULT_CONFIDENCE_THRESHOLD == 0.60
