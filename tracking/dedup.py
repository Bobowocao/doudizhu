"""截图身份。文件 SHA-256 用于精确文件去重，BGR 像素 SHA-256 用于画面去重。"""
from __future__ import annotations

import hashlib
import struct
from pathlib import Path
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    import numpy as np


def file_sha256(path: str | Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def bytes_sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def pixel_sha256(image: np.ndarray) -> str:
    """为解码后的 uint8 BGR 图生成含尺寸的精确指纹。"""
    if image.ndim != 3 or image.shape[2] != 3 or image.dtype.name != "uint8" or not image.size:
        raise ValueError("像素指纹需要非空 uint8 BGR 图像")
    height, width = image.shape[:2]
    digest = hashlib.sha256(b"doudizhu-pixels-v1\0BGR8\0")
    digest.update(struct.pack(">II", width, height))
    digest.update(image.tobytes(order="C"))
    return digest.hexdigest()
