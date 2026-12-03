"""Task 4 截图导入：批量与文件夹加载、浏览切换（说明书 §7）。

本模块只管“一次导进来一叠图、能在里面上一张/下一张”，
不做界面按钮、不做识别、不做 AI、不扣牌、不做重复去重扣牌。
- 批量：按调用方给的顺序加载；任一张坏了整批报错，不静默跳过，
  避免用户以为导进来了、其实少了一张。
- 文件夹：只看顶层文件，按文件名排序；不支持的后缀（如 .txt）
  跳过（这是“文件夹里混了别的文件”，不是坏图）；后缀支持但
  PIL 打不开的图照样报错，不静默丢弃用户截图。
- 浏览：ImageBrowser 只记当前下标，next/previous 到头就停住
  （不循环回绕，避免用户在最后一张按下一张突然回到第一张）；
  空浏览器的 current() 返回 None，不抛异常。
- 与旧导入器的关系：旧 Importer 是“复制留档 + 写记录”那条路，
  本模块是“只读查看”这条路，两者并存；Task 4 不合并它们，
  合并与界面接线是 Task 7/Task 8 的事。
- 与新计数器的关系：本模块不导入、不调用 state/card_counter.py，
  导进来不等于扣牌；重复截图不重复扣牌是 Task 6 的跟踪职责，
  不在本模块里提前做。
"""
from __future__ import annotations

from pathlib import Path
from typing import Iterable, Optional

from capture.image_loader import LoadedImage, allowed_formats, load_image


class ImageBrowser:
    """一叠已加载图片的浏览状态（后端状态，界面以后直接用它）。"""

    def __init__(self, images: Iterable[LoadedImage]) -> None:
        self._images: list[LoadedImage] = list(images)
        self._index: int = 0 if self._images else -1

    @property
    def count(self) -> int:
        return len(self._images)

    @property
    def index(self) -> int:
        return self._index

    @property
    def has_next(self) -> bool:
        return 0 <= self._index < len(self._images) - 1

    @property
    def has_previous(self) -> bool:
        return self._index > 0

    def current(self) -> Optional[LoadedImage]:
        if self._index < 0:
            return None
        return self._images[self._index]

    def next(self) -> Optional[LoadedImage]:
        if self.has_next:
            self._index += 1
        return self.current()

    def previous(self) -> Optional[LoadedImage]:
        if self.has_previous:
            self._index -= 1
        return self.current()

    def go_to(self, index: int) -> LoadedImage:
        if not isinstance(index, int) or isinstance(index, bool):
            raise ValueError(f"下标必须是整数：{index!r}")
        if index < 0 or index >= len(self._images):
            raise IndexError(f"下标越界：{index}（共 {len(self._images)} 张）")
        self._index = index
        return self._images[self._index]

    def filenames(self) -> list[str]:
        return [img.filename for img in self._images]

    def resolutions(self) -> list[tuple[int, int]]:
        return [img.resolution for img in self._images]

    def to_dict(self) -> dict:
        return {
            "count": len(self._images),
            "index": self._index,
            "current": self.current().to_dict() if self.current() else None,
            "images": [img.to_dict() for img in self._images],
        }


class BatchLoader:
    """批量/文件夹入口；单张复用 load_image，不另写一份加载逻辑。"""

    def __init__(self, formats: Optional[Iterable[str]] = None) -> None:
        self._formats = {f.lower() for f in (formats or allowed_formats())}

    def load_single(self, path: str | Path) -> LoadedImage:
        return load_image(path, formats=self._formats)

    def load_batch(self, paths: Iterable[str | Path]) -> ImageBrowser:
        if isinstance(paths, (str, bytes, Path)):
            raise ValueError("批量导入请传路径列表，不要传单个路径字符串")
        images = [load_image(p, formats=self._formats) for p in paths]
        return ImageBrowser(images)

    def load_folder(self, folder: str | Path) -> ImageBrowser:
        folder = Path(folder)
        if not folder.is_dir():
            raise NotADirectoryError(f"不是文件夹：{folder}")
        files = sorted(
            p
            for p in folder.iterdir()
            if p.is_file() and p.suffix.lower() in self._formats
        )
        images = [load_image(p, formats=self._formats) for p in files]
        return ImageBrowser(images)
