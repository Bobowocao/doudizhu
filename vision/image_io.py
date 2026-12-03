"""统一图片读写：用 Python 文件接口 + cv2.imdecode / cv2.imencode。

Windows 下路径含中文时，cv2.imread() / cv2.imwrite() 会因为底层
按字节路径打开文件而失败。本模块改为：

读取：
    Path.read_bytes() 读原始字节
    -> numpy.frombuffer 转成字节数组
    -> cv2.imdecode() 解码

写入：
    cv2.imencode() 编码
    -> 检查编码结果 ok
    -> Path.write_bytes() 写目标路径

这样中文目录、中文文件名都能被 Python 正确处理。

返回值与异常约定（调用方按此依赖）：
- read_image(path, flags=cv2.IMREAD_COLOR) -> np.ndarray
    * 接受 str 与 Path。
    * 默认保留 OpenCV 的 BGR 通道约定；调用方可传解码 flags。
    * 路径不存在或不是文件：抛 FileNotFoundError。
    * 字节无法解码为图片（零字节、非图片内容）：抛 ValueError。
- write_image(path, image, params=None) -> Path
    * 按目标扩展名编码，支持 .png / .jpg / .jpeg。
    * 扩展名不支持：抛 ValueError。
    * 编码失败（ok 为假或空结果）：抛 ValueError，不进入文件写入。
    * 文件写入失败（权限、目录不存在、磁盘等）：异常原样向上抛，
      不吞掉权限错误，不返回虚假成功。
    * 成功时返回写入的 Path。
    * 不创建父目录（沿用各调用方自己的目录创建规则）。

不复制到 ASCII 目录、不重命名/百分号编码、不全局 monkeypatch
cv2.imread / cv2.imwrite、不换 Pillow、不加原子写/缓存/重试。
"""
from __future__ import annotations

from pathlib import Path
from typing import Optional, Sequence

import cv2
import numpy as np

_SUPPORTED_EXTENSIONS = (".png", ".jpg", ".jpeg")


def read_image(path: str | Path, flags: int = cv2.IMREAD_COLOR) -> np.ndarray:
    p = Path(path)
    if not p.is_file():
        raise FileNotFoundError(f"图片不存在：{p}")
    return decode_image(p.read_bytes(), flags, source=p)


def decode_image(raw: bytes, flags: int = cv2.IMREAD_COLOR, *, source: str | Path = "图片") -> np.ndarray:
    if not raw:
        raise ValueError(f"图片内容为空：{source}")
    data = np.frombuffer(raw, dtype=np.uint8)
    try:
        img = cv2.imdecode(data, flags)
    except cv2.error as exc:
        raise ValueError(f"无法解码图片：{source}") from exc
    if img is None:
        raise ValueError(f"无法解码图片：{source}")
    return img


def write_image(path: str | Path, image, params: Optional[Sequence[int]] = None) -> Path:
    p = Path(path)
    ext = p.suffix.lower()
    if ext not in _SUPPORTED_EXTENSIONS:
        raise ValueError(f"不支持的图片扩展名：{ext}（支持 .png/.jpg/.jpeg）")
    encode_params = list(params) if params else []
    ok, encoded = cv2.imencode(ext, image, encode_params)
    if not ok or encoded is None or encoded.size == 0:
        raise ValueError(f"图片编码失败：{p}")
    p.write_bytes(encoded.tobytes())
    return p