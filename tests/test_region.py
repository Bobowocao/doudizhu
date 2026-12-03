"""Task 5.1 第一步：分区标定测试（合成尺寸，只验分区逻辑）。"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pytest

from vision.region import REGION_VERSION, all_regions_pixels, get_region, region_pixels


def test_regions_are_within_image():
    for name in ("hand", "table", "top"):
        r = get_region(name)
        assert 0 <= r.x0 < r.x1 <= 1
        assert 0 <= r.y0 < r.y1 <= 1
        x, y, w, h = r.to_pixels(1179, 544)
        assert x >= 0 and y >= 0 and x + w <= 1179 and y + h <= 544


def test_region_pixels_reference_size():
    # 1179x544 参考尺寸下的分区像素框（第一轮实验标定值）
    assert region_pixels("hand", 1179, 544) == (94, 321, 1050, 223)
    assert region_pixels("table", 1179, 544) == (436, 131, 342, 130)
    assert region_pixels("top", 1179, 544) == (472, 11, 259, 109)


def test_region_scales_with_size():
    # 一半尺寸时，相对坐标不变，像素框按比例缩放
    x, y, w, h = region_pixels("hand", 590, 272)
    assert x == round(0.08 * 590) and y == round(0.59 * 272)


def test_unknown_region_raises():
    with pytest.raises(ValueError):
        get_region("no_such_region")


def test_all_regions_pixels_keys():
    assert set(all_regions_pixels(1179, 544).keys()) == {"hand", "table", "top"}
    assert REGION_VERSION == "region-v0.1.0"
