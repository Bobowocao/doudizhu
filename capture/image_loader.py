"""Task 4 截图导入：单张图片加载（说明书 §7）。

只做导入与查看的后端，不做界面、不做识别、不做 AI、不扣牌。
- 不修改原始截图：只读原文件；需要处理时调用 open_copy()，
  拿到的是内存里的副本，原文件哈希在处理前后不变（测试会验）。
- 不复制、不写盘：本模块不往 output/ 写任何文件；旧的
  capture/importer.py（复制到 output/imported/ + 写 records.jsonl）
  继续保留、互不干扰，Task 7 界面时再决定两条路怎么接。
- 不扣牌：加载只产出 LoadedImage，不调用 state/card_counter.py；
  扣牌只由以后确认的出牌事件触发（Task 6），导入本身不是出牌。
- 格式：说明书 §7 只支持 png/jpg/jpeg/webp；默认从 config.json
  的 image_formats 读（app/settings.py），读不到配置时回落到
  说明书这四种，不接受旧导入器多出来的 bmp，避免两套口径。
- 损坏图：PIL 打不开时转成 ValueError 并带上文件名，不让
  底层 UnidentifiedImageError 直接漏到调用方。
"""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, Optional

from PIL import Image, UnidentifiedImageError

from tracking.dedup import file_sha256

# 说明书 §7 的四种格式；仅当 config.json 读不到时作回落，不是第二权威。
_FALLBACK_FORMATS = frozenset({".png", ".jpg", ".jpeg", ".webp"})


def allowed_formats() -> frozenset[str]:
    """从 config.json 读 image_formats；读不到则回落到说明书四种。"""
    try:
        from app.settings import load_settings

        formats = load_settings().image_formats
        parsed = {("." + f.strip().lower().lstrip(".")) for f in formats if f.strip()}
        return frozenset(parsed) if parsed else _FALLBACK_FORMATS
    except Exception:
        return _FALLBACK_FORMATS


def is_supported(path: str | Path, formats: Optional[Iterable[str]] = None) -> bool:
    allowed = {f.lower() for f in (formats or allowed_formats())}
    return Path(path).suffix.lower() in allowed


@dataclass(frozen=True)
class LoadedImage:
    """一张已加载图片的元数据（不持有像素，查看时按需打开副本）。

    width/height 是 PIL 实测分辨率，不是文件名猜的；
    sha256 供以后 Task 6 重复截图判断用，Task 4 本身不做去重扣牌。
    """

    path: Path
    filename: str
    format: str  # 不带点的后缀小写，如 png
    width: int
    height: int
    sha256: str
    size_bytes: int

    @property
    def resolution(self) -> tuple[int, int]:
        return (self.width, self.height)

    def open_copy(self) -> Image.Image:
        """返回内存副本：调用方画框、裁剪都在副本上做，原文件不动。"""
        with Image.open(self.path) as img:
            img.load()
            return img.copy()

    def to_dict(self) -> dict:
        return {
            "path": str(self.path),
            "filename": self.filename,
            "format": self.format,
            "width": self.width,
            "height": self.height,
            "resolution": [self.width, self.height],
            "sha256": self.sha256,
            "size_bytes": self.size_bytes,
        }


def load_image(path: str | Path, formats: Optional[Iterable[str]] = None) -> LoadedImage:
    """加载单张图片：不存在、不是文件、格式不支持、PIL 打不开都报错。"""
    p = Path(path)
    if not p.exists():
        raise FileNotFoundError(f"图片不存在：{p}")
    if not p.is_file():
        raise ValueError(f"不是文件：{p}")
    allowed = {f.lower() for f in (formats or allowed_formats())}
    if p.suffix.lower() not in allowed:
        raise ValueError(f"不支持的图片格式：{p.suffix}（只支持 {sorted(allowed)}）")
    try:
        with Image.open(p) as img:
            img.load()
            width, height = img.size
    except UnidentifiedImageError as exc:
        raise ValueError(f"无法识别为图片：{p}") from exc
    except OSError as exc:
        raise ValueError(f"图片损坏或无法读取：{p}（{exc}）") from exc
    return LoadedImage(
        path=p,
        filename=p.name,
        format=p.suffix.lower().lstrip("."),
        width=width,
        height=height,
        sha256=file_sha256(p),
        size_bytes=p.stat().st_size,
    )
