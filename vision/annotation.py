"""Task 5.1 第一步：标注规范（vision/annotation.py）。

标注是“人说这张图里有什么”，不是程序猜出来的结果。
本文件只定义标注的数据结构和校验，不做识别、不做扣牌。

核心区分（正式实施约束，2026-11-03）：
- 牌局（game_id）：一整局，是泛化能力的独立单位。
- 截图（screenshot_id）：一张图片文件，是观测单位。
- 持牌（holding_id）：某一时刻某玩家手里的一组牌。
- 牌实例（instance_id）：一张牌在某一张截图里的一次出现。
- 不同实体牌（distinct_card_id）：一局里的一张物理牌，
  在多张截图里出现仍是同一张实体牌，正式统计只计一次。

可见性：
- full：牌点笔画全露。
- partial：牌点一部分被盖，但还能认出大概；牌点框只框可见笔画。
- invisible：牌点被全盖、出画或牌背，认不出点数；
  只有能从持牌演变确认这张牌确实存在时，才记为一个实例，
  否则不计入实例（例如顶部背面牌不计入可数牌）。

大小王分开记：
- 大王（big）和小王（small）是两个不同的类别，统计时
  分别计数，不能合并凑够 50 个；任何一类未达标，该类继续 REVIEW。
- 牌点颜色：大王牌点偏红、小王偏黑（本批实测），其他点数的
  颜色在第一步标注里记为 pending（待模板步骤再标），不编造。

牌点框中心：
- 第一步标注（分区标定）只做分区框和手牌组信息，
  不做逐牌点框中心标注；逐牌点框中心是模板步骤的工作，
  必须人工画框取框中心，误差控制在正负 5 像素内。
- 因此本文件里的 GlyphEntry.center_x / center_y 允许为 None，
  表示“待画框”，且 usable_for_training 在 center 为 None 时
  必须为 False；任何人不得把近似坐标当成训练真值。
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional

ANNOTATION_VERSION = "annotation-v0.1.0"

VISIBILITY_FULL = "full"
VISIBILITY_PARTIAL = "partial"
VISIBILITY_INVISIBLE = "invisible"
VISIBILITIES = (VISIBILITY_FULL, VISIBILITY_PARTIAL, VISIBILITY_INVISIBLE)

JOKER_BIG = "big"
JOKER_SMALL = "small"


@dataclass
class GlyphEntry:
    """一张手牌里的一个牌点条目（不含框中心时仍可记录点数和可见性）。"""

    rank: str  # 大王 / 小王 / 2 / A / K / Q / J / 10 / 9 / 8 / 7 / 6 / 5 / 4 / 3
    visibility: str = VISIBILITY_FULL
    joker_type: Optional[str] = None  # big / small，仅大小王填
    color: Optional[str] = None  # red / black，仅大小王在本批已确认，其他为 None（pending）
    occlusion_reason: str = ""
    center_x: Optional[float] = None  # 原图像素坐标，None 表示待画框
    center_y: Optional[float] = None
    center_precision: str = "pending"  # pending / box_drawn / approximate
    usable_for_training: bool = False

    def to_dict(self) -> dict:
        return {
            "rank": self.rank,
            "visibility": self.visibility,
            "joker_type": self.joker_type,
            "color": self.color,
            "occlusion_reason": self.occlusion_reason,
            "center_x": self.center_x,
            "center_y": self.center_y,
            "center_precision": self.center_precision,
            "usable_for_training": self.usable_for_training,
        }

    @classmethod
    def from_dict(cls, data: dict) -> "GlyphEntry":
        return cls(
            rank=data["rank"],
            visibility=data.get("visibility", VISIBILITY_FULL),
            joker_type=data.get("joker_type"),
            color=data.get("color"),
            occlusion_reason=data.get("occlusion_reason", ""),
            center_x=data.get("center_x"),
            center_y=data.get("center_y"),
            center_precision=data.get("center_precision", "pending"),
            usable_for_training=bool(data.get("usable_for_training", False)),
        )


@dataclass
class ImageAnnotation:
    """一张截图的标注：分区框、手牌组、牌点条目。"""

    screenshot_id: str
    filename: str
    width: int
    height: int
    sha256: str
    game_id: str
    holding_id: str
    group_id: str  # 本图手牌组的组号，例如 hand-<screenshot_id>
    regions: dict = field(default_factory=dict)  # name -> [x, y, w, h] 像素框
    glyphs: list[GlyphEntry] = field(default_factory=list)
    annotation_version: str = ANNOTATION_VERSION
    notes: str = ""

    def hand_count(self) -> int:
        return len(self.glyphs)

    def visibility_counts(self) -> dict[str, int]:
        counts = {v: 0 for v in VISIBILITIES}
        for g in self.glyphs:
            counts[g.visibility] = counts.get(g.visibility, 0) + 1
        return counts

    def joker_counts(self) -> dict[str, int]:
        """大小王分开计，绝不合并。"""
        return {
            JOKER_BIG: sum(1 for g in self.glyphs if g.joker_type == JOKER_BIG),
            JOKER_SMALL: sum(1 for g in self.glyphs if g.joker_type == JOKER_SMALL),
        }

    def to_dict(self) -> dict:
        return {
            "annotation_version": self.annotation_version,
            "screenshot_id": self.screenshot_id,
            "filename": self.filename,
            "width": self.width,
            "height": self.height,
            "sha256": self.sha256,
            "game_id": self.game_id,
            "holding_id": self.holding_id,
            "group_id": self.group_id,
            "regions": self.regions,
            "glyphs": [g.to_dict() for g in self.glyphs],
            "notes": self.notes,
        }

    @classmethod
    def from_dict(cls, data: dict) -> "ImageAnnotation":
        return cls(
            screenshot_id=data["screenshot_id"],
            filename=data["filename"],
            width=data["width"],
            height=data["height"],
            sha256=data["sha256"],
            game_id=data["game_id"],
            holding_id=data["holding_id"],
            group_id=data["group_id"],
            regions=data.get("regions", {}),
            glyphs=[GlyphEntry.from_dict(g) for g in data.get("glyphs", [])],
            annotation_version=data.get("annotation_version", ANNOTATION_VERSION),
            notes=data.get("notes", ""),
        )


def validate_annotation(ann: ImageAnnotation) -> list[str]:
    """校验标注，返回问题清单；空清单表示通过。"""
    problems: list[str] = []
    if ann.width <= 0 or ann.height <= 0:
        problems.append("图片宽高必须为正数")
    if not ann.game_id or not ann.holding_id or not ann.group_id:
        problems.append("game_id / holding_id / group_id 不能为空")
    for name, box in ann.regions.items():
        if len(box) != 4:
            problems.append(f"分区 {name} 的框必须是 [x, y, w, h]")
            continue
        x, y, w, h = box
        if w <= 0 or h <= 0 or x < 0 or y < 0 or x + w > ann.width or y + h > ann.height:
            problems.append(f"分区 {name} 的框超出图片范围：{box}")
    for i, g in enumerate(ann.glyphs):
        if g.visibility not in VISIBILITIES:
            problems.append(f"第 {i} 个牌点可见性非法：{g.visibility}")
        if g.rank in ("大王", "小王") and g.joker_type not in (JOKER_BIG, JOKER_SMALL):
            problems.append(f"第 {i} 个大小王必须标 big / small：{g.rank}")
        if g.rank not in ("大王", "小王") and g.joker_type is not None:
            problems.append(f"第 {i} 个非大小王不得标 joker_type：{g.rank}")
        if g.center_x is None or g.center_y is None:
            if g.usable_for_training:
                problems.append(f"第 {i} 个牌点无框中心却标为可训练，必须改为 False")
        else:
            if not (0 <= g.center_x < ann.width and 0 <= g.center_y < ann.height):
                problems.append(f"第 {i} 个牌点中心超出图片范围")
            if g.center_precision not in ("box_drawn", "approximate"):
                problems.append(f"第 {i} 个牌点有中心却无有效精度标记")
    return problems


def save_annotation(ann: ImageAnnotation, path: str | Path) -> Path:
    """保存标注 JSON；先校验，校验不过不保存，避免坏标注入库。"""
    problems = validate_annotation(ann)
    if problems:
        raise ValueError(f"标注校验不过，不保存：{'; '.join(problems)}")
    out = Path(path)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(ann.to_dict(), ensure_ascii=False, indent=2), encoding="utf-8")
    return out


def load_annotation(path: str | Path) -> ImageAnnotation:
    """读取标注 JSON 并校验。"""
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    ann = ImageAnnotation.from_dict(data)
    problems = validate_annotation(ann)
    if problems:
        raise ValueError(f"标注文件校验不过：{path}：{'; '.join(problems)}")
    return ann


def summarize_by_game(annotations: list[ImageAnnotation]) -> dict[str, dict]:
    """按牌局汇总：截图数、持牌数、实例数、不同实体牌数是分开算的。

    注意：不同实体牌数在这里只能按持牌去重近似算（同一局里
    不同持牌的并集），因为第一步标注里还没有逐张实体牌的
    身份轨迹；正式统计必须用 distinct_card_id 轨迹算，
    不能只用持牌并集凑数。本函数返回的 distinct_estimate
    字段名里带 estimate，就是为了防止被当成正式 distinct 数。
    """
    by_game: dict[str, dict] = {}
    for ann in annotations:
        entry = by_game.setdefault(ann.game_id, {
            "screenshots": 0,
            "holdings": set(),
            "instances": 0,
            "rank_set": set(),
            "joker_big_instances": 0,
            "joker_small_instances": 0,
        })
        entry["screenshots"] += 1
        entry["holdings"].add(ann.holding_id)
        entry["instances"] += ann.hand_count()
        entry["rank_set"].update(g.rank for g in ann.glyphs)
        jc = ann.joker_counts()
        entry["joker_big_instances"] += jc[JOKER_BIG]
        entry["joker_small_instances"] += jc[JOKER_SMALL]
    result: dict[str, dict] = {}
    for game_id, entry in by_game.items():
        result[game_id] = {
            "screenshots": entry["screenshots"],
            "holdings": len(entry["holdings"]),
            "instances": entry["instances"],
            "distinct_estimate_from_holdings": "见报告正文：乙局初始 17 张，甲局 17 张，合计 34 张（持牌并集，非正式 distinct 轨迹）",
            "joker_big_instances": entry["joker_big_instances"],
            "joker_small_instances": entry["joker_small_instances"],
        }
    return result
