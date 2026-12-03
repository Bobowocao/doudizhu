"""Task 5.1 第一步：标注工具（tools/annotate_real.py）。

本工具只做标注的记录、校验和保存，不做识别、不做扣牌。
鼠标框选界面是 Task 7 的事，本工具目前只提供函数接口：
调用方把人工确认的分区框、手牌点数和可见性传进来，
工具校验后保存为标注 JSON；框中心为 None 时，
usable_for_training 必须为 False，工具会强制校验这一点。

正式约束：
- 标注文件里必须有 game_id / holding_id / group_id，
  否则无法按牌局统计，也无法做跨牌局稳定性检查。
- 大小王必须分开记 big / small，不能合并。
- 分区框来自 vision/region.py 的相对坐标换算，
  不得手写一个分区框就入库而不留版本和来源。
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from tracking.dedup import file_sha256
from vision.annotation import (
    GlyphEntry,
    ImageAnnotation,
    load_annotation,
    save_annotation,
    validate_annotation,
)
from vision.region import all_regions_pixels

__all__ = [
    "build_annotation",
    "save_annotation",
    "load_annotation",
    "validate_annotation",
    "regions_for_image",
]


def regions_for_image(width: int, height: int) -> dict[str, list[int]]:
    """按分区版本换算像素框，返回 name -> [x, y, w, h]。"""
    pixels = all_regions_pixels(width, height)
    return {name: list(box) for name, box in pixels.items()}


def build_annotation(
    image_path: str | Path,
    game_id: str,
    holding_id: str,
    glyphs: list[GlyphEntry],
    notes: str = "",
) -> ImageAnnotation:
    """从一张图片和人工确认的手牌条目建标注；图片只读，不修改原图。

    image_path 必须是 dataset/raw/ 里的原始截图；
    宽高和 SHA-256 从文件实测，不由调用方手写，避免标错图。
    """
    path = Path(image_path)
    if not path.exists():
        raise FileNotFoundError(f"图片不存在：{path}")
    # 只读宽高：用 PIL，不修改原图
    from PIL import Image

    with Image.open(path) as im:
        width, height = im.size
    ann = ImageAnnotation(
        screenshot_id=path.stem,
        filename=path.name,
        width=width,
        height=height,
        sha256=file_sha256(path),
        game_id=game_id,
        holding_id=holding_id,
        group_id=f"hand-{path.stem}",
        regions=regions_for_image(width, height),
        glyphs=list(glyphs),
        notes=notes,
    )
    problems = validate_annotation(ann)
    if problems:
        raise ValueError(f"标注校验不过：{'; '.join(problems)}")
    return ann


def build_glyph(
    rank: str,
    visibility: str = "full",
    joker_type=None,
    color=None,
    occlusion_reason: str = "",
) -> GlyphEntry:
    """建一个牌点条目；第一步不填框中心，usable_for_training 为 False。"""
    return GlyphEntry(
        rank=rank,
        visibility=visibility,
        joker_type=joker_type,
        color=color,
        occlusion_reason=occlusion_reason,
        center_x=None,
        center_y=None,
        center_precision="pending",
        usable_for_training=False,
    )
