"""识别结果可视化：把检测框 + 点数 + 置信度画回原图，存到 output/。

用途：人工复核识别对不对、失败图留档迭代。画框不改变记牌数字。
"""
from __future__ import annotations

import cv2
from pathlib import Path

from models.base import CardDetection
from vision.image_io import read_image, write_image


def visualize(image_path: str, detections: list[CardDetection], out_path: str | Path) -> Path:
    img = read_image(image_path, cv2.IMREAD_COLOR)
    for det in detections:
        if not det.bbox:
            continue
        x, y, w, h = det.bbox
        color = (0, 180, 0) if det.confidence >= 0.60 else (0, 140, 255)
        cv2.rectangle(img, (x, y), (x + w, y + h), color, 2)
        label = f"{det.rank} {det.confidence:.2f}"
        cv2.putText(img, label, (x, max(15, y - 5)), cv2.FONT_HERSHEY_SIMPLEX,
                    0.6, color, 2, cv2.LINE_AA)
    out = Path(out_path)
    out.parent.mkdir(parents=True, exist_ok=True)
    write_image(out, img)
    return out