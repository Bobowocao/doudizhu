"""Task 5 预处理（说明书 §8.3 前两步：读原图、查分辨率、预处理）。

不重复造轮子：灰度/去噪/二值化直接复用 vision/preprocess.py
的 load_gray/load_color/denoise/binarize，本模块只按 §8.3 的
步骤把它们串成一个带调试信息的 PreprocessResult。
- 不改原图：只读，不写回原路径。
- 分辨率只报告、不设通过门限：合成图和真实截图尺寸差很多，
  在 Task 5 硬设一个最小尺寸会把合法小图误杀；空图（0 宽/高）
  仍报错，因为那不是一张能识别的图。
"""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

import numpy as np

from vision.preprocess import binarize, load_color, load_gray


@dataclass
class PreprocessResult:
    path: Path
    width: int
    height: int
    gray: np.ndarray
    binary: np.ndarray

    @property
    def resolution(self) -> tuple[int, int]:
        return (self.width, self.height)


def preprocess_image(image_path: str | Path) -> PreprocessResult:
    """读图 → 灰度 → 二值；读不到或空图时报错，不返回空结果冒充。"""
    p = Path(image_path)
    # cv2.imread 读不到返回 None，load_gray/load_color 已转 FileNotFoundError。
    gray = load_gray(str(p))
    _color = load_color(str(p))
    if gray.size == 0 or gray.shape[0] == 0 or gray.shape[1] == 0:
        raise ValueError(f"图片为空，无法识别：{p}")
    binary = binarize(gray)
    height, width = gray.shape[:2]
    return PreprocessResult(path=p, width=width, height=height, gray=gray, binary=binary)
