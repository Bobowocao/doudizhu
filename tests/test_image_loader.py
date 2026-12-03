"""Task 4-1：capture/image_loader.py 测试（只测导入，不测识别、不测扣牌）。

测试图是本测试现场用 PIL 生成的纯色图，仅用于验导入流程，
明确标记为测试数据，不代表任何真实游戏截图、不谈识别准确率。
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pytest
from PIL import Image

from capture.image_loader import LoadedImage, load_image
from tracking.dedup import file_sha256


def _make_image(path, size=(320, 240), color=(200, 30, 30)):
    Image.new("RGB", size, color).save(path)
    return path


def test_load_single_png_reports_filename_and_resolution(tmp_path):
    p = _make_image(tmp_path / "shot.png", (800, 600))
    img = load_image(p)
    assert isinstance(img, LoadedImage)
    assert img.filename == "shot.png"
    assert img.format == "png"
    assert img.resolution == (800, 600)
    assert img.width == 800 and img.height == 600
    assert img.sha256 == file_sha256(p)
    assert img.size_bytes == p.stat().st_size


def test_load_jpg_jpeg_webp_and_uppercase_suffix(tmp_path):
    for name, size in (("a.jpg", (100, 50)), ("b.jpeg", (101, 51)), ("c.webp", (102, 52)), ("D.PNG", (103, 53))):
        img = load_image(_make_image(tmp_path / name, size))
        assert img.resolution == size, name
    assert load_image(tmp_path / "D.PNG").format == "png"


def test_load_rejects_missing_not_file_and_unsupported(tmp_path):
    with pytest.raises(FileNotFoundError):
        load_image(tmp_path / "nope.png")
    with pytest.raises(ValueError):
        load_image(tmp_path)  # 文件夹不是文件
    txt = tmp_path / "note.txt"
    txt.write_text("not an image")
    with pytest.raises(ValueError):
        load_image(txt)
    bmp = _make_image(tmp_path / "old.bmp", (10, 10))
    # 说明书 §7 只有 png/jpg/jpeg/webp，旧导入器多支持的 bmp 在此不接受。
    with pytest.raises(ValueError):
        load_image(bmp)


def test_load_rejects_corrupt_image_with_suffix(tmp_path):
    bad = tmp_path / "bad.png"
    bad.write_bytes(b"this is not a png at all")
    with pytest.raises(ValueError, match="bad.png"):
        load_image(bad)


def test_original_file_untouched_after_open_copy(tmp_path):
    p = _make_image(tmp_path / "orig.png", (64, 64))
    before = file_sha256(p)
    img = load_image(p)
    copy = img.open_copy()
    assert copy.size == (64, 64)
    # 在副本上乱画也不能动原文件。
    copy.paste((0, 0, 0), (0, 0, 64, 64))
    assert file_sha256(p) == before
    assert img.to_dict()["filename"] == "orig.png"
    assert img.to_dict()["resolution"] == [64, 64]
