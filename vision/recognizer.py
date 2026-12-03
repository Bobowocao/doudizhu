"""第一版牌面识别：OpenCV 轮廓定位 + 模板匹配。

流程：
1. 读图 → 灰度 → 二值 → 找白色矩形轮廓（牌面），按面积与长宽比过滤，
   按 x 排序（从左到右）。
2. 每张牌取左上角 56x56 区域（点数区）与 15 张模板做归一化互相关，
   取最高分作为点数与置信度。
3. 找不到牌面轮廓时返回空列表，不编造结果。

已知局限（已写进 README，不冒充真实准确率）：
- 只对“牌面分开、不重叠、白底、左上角有文字”的图可靠，合成图就是按
  这个口径生成的；真实游戏截图里牌常常重叠、带花色与底纹，轮廓与
  模板都会失效，届时多为低置信度 pending，靠人工确认兜底。
- 不做花色识别，斗地主记牌本来就只按点数统计。
"""
from __future__ import annotations

import cv2
import numpy as np

from models.base import CardDetection
from vision.preprocess import load_color, load_gray, binarize
from vision.templates import build_templates, TEMPLATE_W, TEMPLATE_H


class TemplateRecognizer:
    """可替换的识别器实现；未来 YOLO 版实现同样的 recognize 签名即可。"""

    def __init__(self):
        self.templates = build_templates()

    def _find_cards(self, binary: np.ndarray) -> list[tuple[int, int, int, int]]:
        contours, _ = cv2.findContours(binary, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        boxes = []
        for cnt in contours:
            x, y, w, h = cv2.boundingRect(cnt)
            if w < 40 or h < 60 or w > 400 or h > 600:
                continue
            aspect = w / max(h, 1)
            if not (0.45 <= aspect <= 1.1):
                continue
            if cv2.contourArea(cnt) < 0.6 * w * h:
                continue
            boxes.append((x, y, w, h))
        # 去重叠：同一张牌可能出两个框时保留最大的
        boxes = sorted(boxes, key=lambda b: b[2] * b[3], reverse=True)
        kept: list[tuple[int, int, int, int]] = []
        for b in boxes:
            overlap = False
            for k in kept:
                ix = max(0, min(b[0] + b[2], k[0] + k[2]) - max(b[0], k[0]))
                iy = max(0, min(b[1] + b[3], k[1] + k[3]) - max(b[1], k[1]))
                if ix * iy > 0.5 * min(b[2] * b[3], k[2] * k[3]):
                    overlap = True
                    break
            if not overlap:
                kept.append(b)
        return sorted(kept, key=lambda b: b[0])

    def recognize(self, image_path: str) -> list[CardDetection]:
        color = load_color(image_path)
        gray = load_gray(image_path)
        binary = binarize(gray)
        boxes = self._find_cards(binary)
        results: list[CardDetection] = []
        for (x, y, w, h) in boxes:
            # 在牌左上角取一块比模板稍大的区域做滑动匹配，容忍轮廓框
            # 与真实牌面边缘差 1~3 像素的偏移；直接定点裁剪会在中文
            # 点数上丢分（实测：小王定点 0.56，滑动后 0.86）。
            # 向外扩 6 像素取区域：轮廓框常比真实牌面内收 1 像素，
            # 模板对齐位置可能在框外 1 像素处，不扩就搜不到。
            x0, y0 = max(0, x - 6), max(0, y - 6)
            region = gray[y0:y0 + TEMPLATE_H + 36, x0:x0 + TEMPLATE_W + 36]
            if region.shape[0] < TEMPLATE_H or region.shape[1] < TEMPLATE_W:
                continue
            best_rank, best_score = None, -1.0
            for rank, tmpl in self.templates.items():
                res = cv2.matchTemplate(region, tmpl, cv2.TM_CCOEFF_NORMED)
                _, score, _, _ = cv2.minMaxLoc(res)
                score = float(score)
                if score > best_score:
                    best_score, best_rank = score, rank
            # matchTemplate 在全白/全黑 patch 上会出 nan，做保护
            if best_rank is None or not np.isfinite(best_score):
                best_rank, best_score = "3", 0.0
            # 置信度钳到 0~1；负分按 0 计
            conf = max(0.0, min(1.0, best_score))
            results.append(CardDetection(rank=best_rank, confidence=conf, bbox=[x, y, w, h]))
        return results


def recognize_image(image_path: str) -> list[CardDetection]:
    return TemplateRecognizer().recognize(image_path)
