"""Task 4-2：capture/batch_loader.py 测试（只测导入与切换）。

测试图是本测试现场用 PIL 生成的纯色图，仅用于验导入/切换流程，
明确标记为测试数据，不代表任何真实游戏截图、不谈识别准确率。
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pytest
from PIL import Image

from capture.batch_loader import BatchLoader, ImageBrowser


def _make_image(path, size, color=(10, 100, 200)):
    Image.new("RGB", size, color).save(path)
    return path


def _folder_with_10(tmp_path):
    folder = tmp_path / "shots"
    folder.mkdir()
    # 说明书 §7 验收：导入 10 张，能够正常切换、查看和读取分辨率。
    sizes = [(800, 600), (801, 601), (802, 602), (803, 603), (804, 604),
             (805, 605), (806, 606), (807, 607), (808, 608), (809, 609)]
    for i, size in enumerate(sizes):
        _make_image(folder / f"shot_{i:02d}.png", size)
    (folder / "note.txt").write_text("not an image, should be skipped")
    return folder, sizes


def test_batch_preserves_order_and_reports_resolution(tmp_path):
    a = _make_image(tmp_path / "a.png", (100, 50))
    b = _make_image(tmp_path / "b.jpg", (200, 100))
    browser = BatchLoader().load_batch([a, b])
    assert browser.count == 2
    assert browser.filenames() == ["a.png", "b.jpg"]
    assert browser.resolutions() == [(100, 50), (200, 100)]
    assert browser.current().filename == "a.png"


def test_batch_rejects_bad_file_and_single_string(tmp_path):
    good = _make_image(tmp_path / "good.png", (10, 10))
    with pytest.raises(FileNotFoundError):
        BatchLoader().load_batch([good, tmp_path / "missing.png"])
    with pytest.raises(ValueError):
        BatchLoader().load_batch(str(good))


def test_folder_import_10_images_and_navigation(tmp_path):
    folder, sizes = _folder_with_10(tmp_path)
    browser = BatchLoader().load_folder(folder)
    assert browser.count == 10  # .txt 被跳过，不计入
    assert browser.current().filename == "shot_00.png"
    assert browser.current().resolution == sizes[0]
    # 一路下一张到最后，再按下一张应停住不回绕。
    for i in range(1, 10):
        assert browser.next().filename == f"shot_{i:02d}.png"
        assert browser.current().resolution == sizes[i]
    assert browser.has_next is False
    assert browser.next().filename == "shot_09.png"
    # 上一张回到开头，再按上一张应停住。
    for i in range(8, -1, -1):
        assert browser.previous().filename == f"shot_{i:02d}.png"
    assert browser.has_previous is False
    assert browser.previous().filename == "shot_00.png"
    # 跳转与越界。
    assert browser.go_to(5).filename == "shot_05.png"
    assert browser.index == 5
    with pytest.raises(IndexError):
        browser.go_to(10)
    with pytest.raises(IndexError):
        browser.go_to(-1)


def test_folder_rejects_not_a_folder_and_empty_browser(tmp_path):
    with pytest.raises(NotADirectoryError):
        BatchLoader().load_folder(tmp_path / "nope")
    empty = ImageBrowser([])
    assert empty.count == 0 and empty.current() is None
    assert empty.next() is None and empty.previous() is None
    assert empty.has_next is False and empty.has_previous is False


def test_folder_skips_unsupported_but_fails_on_corrupt_supported(tmp_path):
    folder = tmp_path / "mixed"
    folder.mkdir()
    _make_image(folder / "ok.png", (20, 20))
    (folder / "bad.png").write_bytes(b"not a png")
    with pytest.raises(ValueError, match="bad.png"):
        BatchLoader().load_folder(folder)


def test_load_single_via_batch_loader(tmp_path):
    p = _make_image(tmp_path / "one.webp", (33, 44))
    img = BatchLoader().load_single(p)
    assert img.filename == "one.webp" and img.resolution == (33, 44)
