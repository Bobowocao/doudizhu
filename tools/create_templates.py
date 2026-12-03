"""Task 5 模板制作工具核心（说明书 §8.6）。

只做“裁剪 + 标注 + 保存”这三步，不做鼠标交互界面：
- 鼠标在图上框选是界面交互，归 Task 7；本模块接受调用方
  传来的 bbox [x, y, w, h]，界面以后把鼠标框选结果传进来即可。
- 裁剪对象是原图里的区域，保存的是裁出来的 PNG，不改原图。
- 点数接受 Rank 枚举、显示名（大/小/大王/小王）或内部代号
  （BJ/SJ/2/...），统一转成内部代号作文件名，避免两套名字。
- 保存目录默认 dataset/templates/（config.json 的 templates_dir），
  同名文件不静默覆盖，自动加 _2、_3 后缀。
- 本工具不改变现有模板库 vision/templates.py 的内置渲染模板；
  它产出的是用户从真实截图裁出来的新模板文件，供以后替换
  或扩充模板库时人工挑选，不自动接入识别管线。
"""
from __future__ import annotations

from pathlib import Path
from typing import Union

import cv2

from game_profiles.doudizhu import normalize_rank
from models.card import Rank
from vision.image_io import read_image, write_image

RankInput = Union[str, Rank]


def _rank_code(rank: RankInput) -> str:
    if isinstance(rank, Rank):
        value = rank.value
    else:
        value = str(rank)
    if value in ("大王", "大"):
        return "BJ"
    if value in ("小王", "小"):
        return "SJ"
    return normalize_rank(value)


def create_template(
    image_path: str | Path,
    bbox: list[int] | tuple[int, int, int, int],
    rank: RankInput,
    templates_dir: str | Path | None = None,
) -> Path:
    """从原图裁 bbox 区域，标注点数后保存为 PNG，返回保存路径。"""
    src = Path(image_path)
    if not src.is_file():
        raise FileNotFoundError(f"图片不存在：{src}")
    if len(bbox) != 4:
        raise ValueError(f"bbox 必须是 [x, y, w, h] 四个数：{bbox!r}")
    x, y, w, h = (int(v) for v in bbox)
    if w <= 0 or h <= 0 or x < 0 or y < 0:
        raise ValueError(f"bbox 非法：{bbox!r}")
    img = read_image(src, cv2.IMREAD_COLOR)
    height, width = img.shape[:2]
    if x + w > width or y + h > height:
        raise ValueError(f"bbox 超出图片范围 {width}x{height}：{bbox!r}")
    code = _rank_code(rank)
    if templates_dir is None:
        try:
            from app.settings import load_settings

            templates_dir = Path(load_settings().output.templates_dir)
        except Exception:
            templates_dir = Path(__file__).resolve().parents[1] / "dataset" / "templates"
    out_dir = Path(templates_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    crop = img[y:y + h, x:x + w]
    base = f"{code}_{w}x{h}"
    out = out_dir / f"{base}.png"
    suffix = 2
    while out.exists():
        out = out_dir / f"{base}_{suffix}.png"
        suffix += 1
    write_image(out, crop)
    return out
