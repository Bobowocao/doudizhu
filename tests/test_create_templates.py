"""Task 5-4：模板制作工具测试（裁剪 + 标注 + 保存）。

测试图是现场生成的纯色图，仅验裁剪尺寸与保存逻辑；
不含真实截图模板，也不代表任何真实识别效果。
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import cv2
import numpy as np
import pytest

from models.card import Rank
from tools.create_templates import create_template
from tracking.dedup import file_sha256
from vision.image_io import read_image, write_image


def _image(tmp_path, name="src.png"):
    p = tmp_path / name
    write_image(p, np.full((200, 300, 3), 255, dtype=np.uint8))
    return p


def test_create_template_crops_and_saves(tmp_path):
    p = _image(tmp_path)
    out = create_template(p, [10, 20, 56, 56], Rank.ACE, templates_dir=tmp_path / "tpl")
    assert out.exists() and out.name.startswith("A_56x56")
    saved = read_image(out, cv2.IMREAD_COLOR)
    assert saved.shape[1] == 56 and saved.shape[0] == 56


def test_create_template_rank_names_and_no_overwrite(tmp_path):
    p = _image(tmp_path)
    out1 = create_template(p, [0, 0, 30, 40], "大王", templates_dir=tmp_path / "tpl")
    out2 = create_template(p, [0, 0, 30, 40], Rank.BIG_JOKER, templates_dir=tmp_path / "tpl")
    assert out1.name == "BJ_30x40.png"
    assert out2.name == "BJ_30x40_2.png"  # 同名不静默覆盖
    assert out1.exists() and out2.exists()


def test_create_template_rejects_bad_bbox_and_rank(tmp_path):
    p = _image(tmp_path)
    out_dir = tmp_path / "tpl"
    with pytest.raises(ValueError):
        create_template(p, [0, 0, 0, 10], "A", templates_dir=out_dir)
    with pytest.raises(ValueError):
        create_template(p, [290, 0, 30, 30], "A", templates_dir=out_dir)
    with pytest.raises(ValueError):
        create_template(p, [0, 0, 10, 10], "不存在", templates_dir=out_dir)
    with pytest.raises(FileNotFoundError):
        create_template(tmp_path / "nope.png", [0, 0, 10, 10], "A", templates_dir=out_dir)


def test_create_template_leaves_original_untouched(tmp_path):
    p = _image(tmp_path)
    before = file_sha256(p)
    create_template(p, [0, 0, 50, 50], "K", templates_dir=tmp_path / "tpl")
    assert file_sha256(p) == before
