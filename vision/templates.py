"""模板生成：与 dataset/synthetic.py 用同一套渲染口径。

V1 的模板匹配基线：把点数文字（大/小/2/A/.../10）用 OpenCV 内置
字体画在白底小图上。优点是零依赖、Windows 上开箱即用；缺点是
真实游戏牌面字体、花色、缩放、光影都和模板不同，匹配分会掉到
低置信度区——这正是本项目把“低置信度不扣牌、人工确认”写进规则
的原因。模板库以后可替换为真实牌面裁剪或 YOLO 检测框，接口不变。
"""
from __future__ import annotations

import cv2
import numpy as np

from game_profiles.doudizhu import RANKS, DISPLAY

TEMPLATE_W, TEMPLATE_H = 56, 56
FONT = cv2.FONT_HERSHEY_SIMPLEX
FONT_SCALE = 0.9
THICKNESS = 2


def render_rank_patch(rank: str) -> np.ndarray:
    """画一张 56x56 白底黑字点数图；与合成卡左上角区域同口径。"""
    patch = np.full((TEMPLATE_H, TEMPLATE_W), 255, dtype=np.uint8)
    text = DISPLAY[rank]
    (tw, th), _ = cv2.getTextSize(text, FONT, FONT_SCALE, THICKNESS)
    x = 8
    y = 8 + th + 4
    # 10 是两字符，x 保持 8，与合成卡一致即可；模板与裁剪同口径最重要。
    cv2.putText(patch, text, (x, y), FONT, FONT_SCALE, 0, THICKNESS, cv2.LINE_AA)
    return patch


def build_templates() -> dict[str, np.ndarray]:
    return {r: render_rank_patch(r) for r in RANKS}
