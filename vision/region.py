"""Task 5.1 第一步：分区标定（vision/region.py）。

分区只表示“牌可能出现的大致范围”，不是牌的实际位置。
分区坐标用相对坐标（0~1，相对原图宽高），参考分辨率为
1179x544；其他分辨率按宽高缩放，不硬编码像素。

标定来源（第一轮实验标定，不是正式验收标定）：
- 10 张真实截图（dataset/raw/，全部 1179x544，2 局）的人工目测
  加调试图对照：手牌区、桌面区、顶部区的带位置。
- 手牌带：底部手牌的牌点带在原图 y 约 330~370（单字母）和
  y 约 330~430（JOKER 竖排），手牌区整体 y 约 320~544。
- 桌面区：中部出牌在原图 y 约 131~235、x 约 443~736。
- 顶部区：顶部正面小牌在原图 y 约 11~117、x 约 512~685。
分区带比上述实测范围略宽，留出余量，避免把牌顶或牌边切掉；
分区带宽不等于定位精度，定位精度由 hand_locator 的门限决定。

正式约束（用户 2026-11-03 第二轮补充后确认）：
- 分区定义本身也要版本化；本文件版本号见 REGION_VERSION。
- 分区带调整必须记录标定数据、修改原因和验证结果，
  并用未参与标定的独立牌局重新验证，不能为了让当前
  测试通过而随意放宽分区带。
"""
from __future__ import annotations

from dataclasses import dataclass

REGION_VERSION = "region-v0.1.0"
REFERENCE_WIDTH = 1179
REFERENCE_HEIGHT = 544
CALIBRATION_IMAGES = [
    "photo-5.jpg",
    "photo_1-2.jpg",
    "photo_2.jpg",
    "photo_3.jpg",
    "photo_4.jpg",
    "photo_5.jpg",
    "photo_6.jpg",
    "photo_7.jpg",
    "photo_8.jpg",
    "photo_9.jpg",
]
CALIBRATION_GAMES = ["game-A-practice", "game-B-room875150"]
CALIBRATION_NOTE = (
    "第一轮实验标定：10 张图、2 局的人工目测加调试图对照。"
    "正式验收标定必须用未参与本标定的独立牌局重新验证。"
)


@dataclass(frozen=True)
class Region:
    """一个分区，相对坐标，x0<x1，y0<y1，均在 0~1 之间。"""

    name: str
    x0: float
    y0: float
    x1: float
    y1: float

    def to_pixels(self, width: int, height: int) -> tuple[int, int, int, int]:
        """返回像素框 [x, y, w, h]，x/y 为左上角，w/h 为宽高。"""
        if width <= 0 or height <= 0:
            raise ValueError("图片宽高必须为正数")
        x = int(round(self.x0 * width))
        y = int(round(self.y0 * height))
        w = int(round(self.x1 * width)) - x
        h = int(round(self.y1 * height)) - y
        return (x, y, w, h)

    def to_dict(self) -> dict:
        return {"name": self.name, "x0": self.x0, "y0": self.y0, "x1": self.x1, "y1": self.y1}


# 分区定义：相对坐标，第一轮实验版本 region-v0.1.0。
# 手牌区：x 0.08~0.97（约 94~1144），y 0.59~1.00（约 321~544）。
# 桌面区：x 0.37~0.66（约 436~778），y 0.24~0.48（约 131~261）。
# 顶部区：x 0.40~0.62（约 472~731），y 0.02~0.22（约 11~120）。
REGIONS: dict[str, Region] = {
    "hand": Region("hand", 0.08, 0.59, 0.97, 1.00),
    "table": Region("table", 0.37, 0.24, 0.66, 0.48),
    "top": Region("top", 0.40, 0.02, 0.62, 0.22),
}

# 明确排除在牌搜索之外的区域（只做文档和调试，不参与定位）：
# 左侧头像区约 x 0~0.13、y 0.30~0.65；右侧木纹按钮区约 x 0.88~1.00。
# 上一轮的错误框几乎全来自这两个区，所以定位时不得把这两个区
# 的暗/红像素峰当成牌点峰。
EXCLUDED_ZONES: dict[str, Region] = {
    "left_avatar": Region("left_avatar", 0.00, 0.30, 0.13, 0.65),
    "right_wood": Region("right_wood", 0.88, 0.00, 1.00, 1.00),
}


def get_region(name: str) -> Region:
    """按名取分区，未知名报错，不返回默认分区，避免静默错区。"""
    if name not in REGIONS:
        raise ValueError(f"未知分区：{name}，可选：{sorted(REGIONS)}")
    return REGIONS[name]


def region_pixels(name: str, width: int, height: int) -> tuple[int, int, int, int]:
    """取某分区在给定图片尺寸下的像素框。"""
    return get_region(name).to_pixels(width, height)


def all_regions_pixels(width: int, height: int) -> dict[str, tuple[int, int, int, int]]:
    """全部三个分区的像素框，用于调试图和标注文件。"""
    return {name: region.to_pixels(width, height) for name, region in REGIONS.items()}
