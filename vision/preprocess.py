"""OpenCV 预处理：只做图像层面的事，不认牌。"""
from __future__ import annotations

import cv2
import numpy as np

from vision.image_io import read_image


def load_gray(path: str) -> np.ndarray:
    img = read_image(path, cv2.IMREAD_COLOR)
    return cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)


def load_color(path: str) -> np.ndarray:
    return read_image(path, cv2.IMREAD_COLOR)


def denoise(gray: np.ndarray) -> np.ndarray:
    return cv2.GaussianBlur(gray, (3, 3), 0)


def binarize(gray: np.ndarray) -> np.ndarray:
    """白牌面 vs 深色背景的粗分割；真实牌桌光影复杂时本步只是初筛。"""
    _, binary = cv2.threshold(denoise(gray), 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU)
    return binary