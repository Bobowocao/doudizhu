"""Task 5.1 第二步A：视觉大模型标注的数据模型与校验（vision/vlm_annotation.py）。

本文件只做数据校验、保存、可视化和质量报告，不做模板库、
不算模板分数曲线、不改定位器和门限、不接点数识别管线、
不接自动扣牌、不进 Task 7。

重要前提（用户令）：
- 大模型自动标注是候选标注，不是人工真值。
- 所有模型输出的 review_status 初始值只能是 candidate
  （等待人工抽查）或 REVIEW（模型自认不确定），
  绝不能直接写成已确认的真值；人工抽查入口是
  validated 文件里的 review_status 和 validation_errors，
  人工确认后才能升级状态，程序不得自动升级。
- 视觉模型置信度不是准确率，不能直接作为校准后的识别概率。
  本文件里 model_confidence 只能是模型原始输出的分数
  （如果模型没有返回分数，就记为 None，不得编造），
  且必须和最终状态分开保存；校准后的置信度是以后
  单独的校准步骤，不在本文件里由原始分数冒充。
- 模型原始输出和程序校验后的结果分开保存，程序不得
  静默修改模型输出的框和点数；校验发现问题时，
  只在 validated 文件里记 validation_errors 并把
  review_status 置为 REVIEW，不改原框、不改原点数。

字段说明：
- game_id：牌局号；image_id：截图文件名去后缀；
  hand_id：本实例所在牌组的组号（手牌组 / 桌面组 / 顶部组），
  不是单张牌的号；entity_id：本实例在本图本组内的唯一号，
  格式 <game>-<image>-<zone>-<序号>，仅保证图内唯一，
  不声称跨截图的同一实体牌追踪（跨截图实体追踪是以后
  单独的工作，不得用本 entity_id 冒充 distinct_card_id）。
- rank：大王 / 小王 / 2 / A / K / Q / J / 10 / 9 / 8 / 7 / 6 / 5 / 4 / 3。
- suit：spade / heart / diamond / club / none（大小王无花色）/
  unknown（看不清，不猜）。
- visibility：full / partial / invisible；partial 时 glyph_bbox
  只框实际可见的字形区域，不得框被盖掉的部分。
- glyph_bbox：[x, y, w, h]，原图像素坐标，x/y 为左上角。
- model_confidence：模型原始分数或 None，绝不是校准概率。
- review_status：candidate（等待人工抽查）/ REVIEW（需人工复核）。
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional

VLM_ANNOTATION_VERSION = "vlm-annotation-v0.1.0"
MODEL_NAME = "muse_visual_grounding_and_reading"

REVIEW_CANDIDATE = "candidate"
REVIEW_NEEDED = "REVIEW"
REVIEW_STATUSES = (REVIEW_CANDIDATE, REVIEW_NEEDED)

VISIBILITY_FULL = "full"
VISIBILITY_PARTIAL = "partial"
VISIBILITY_INVISIBLE = "invisible"

NEGATIVE_CATEGORIES = (
    "card_edge",  # 牌边（竖直牌边线）
    "wood",  # 木纹框
    "avatar",  # 头像框
    "button",  # 按钮
    "ui_other",  # 其他 UI 干扰（含顶部左侧小 UI 牌）
    "card_back",  # 背面牌（点数未知，不计入可数牌）
)

RANKS = ("大王", "小王", "2", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "3")
SUITS = ("spade", "heart", "diamond", "club", "none", "unknown")


@dataclass
class VLMInstance:
    game_id: str
    image_id: str
    hand_id: str
    entity_id: str
    rank: str
    suit: str
    visibility: str
    glyph_bbox: list[int]
    model_confidence: Optional[float] = None
    review_status: str = REVIEW_CANDIDATE
    zone: str = "hand"
    notes: str = ""

    def to_dict(self) -> dict:
        return {
            "game_id": self.game_id,
            "image_id": self.image_id,
            "hand_id": self.hand_id,
            "entity_id": self.entity_id,
            "rank": self.rank,
            "suit": self.suit,
            "visibility": self.visibility,
            "glyph_bbox": list(self.glyph_bbox),
            "model_confidence": self.model_confidence,
            "review_status": self.review_status,
            "zone": self.zone,
            "notes": self.notes,
        }

    @classmethod
    def from_dict(cls, data: dict) -> "VLMInstance":
        return cls(
            game_id=data.get("game_id", ""),
            image_id=data.get("image_id", ""),
            hand_id=data.get("hand_id", ""),
            entity_id=data.get("entity_id", ""),
            rank=data.get("rank", ""),
            suit=data.get("suit", ""),
            visibility=data.get("visibility", ""),
            glyph_bbox=list(data.get("glyph_bbox", [])),
            model_confidence=data.get("model_confidence"),
            review_status=data.get("review_status", REVIEW_CANDIDATE),
            zone=data.get("zone", "hand"),
            notes=data.get("notes", ""),
        )


@dataclass
class NegativeSample:
    category: str
    bbox: list[int]
    note: str = ""
    precision: str = "approximate_visual"  # measured（旧管线实测框）/ approximate_visual（目测约数）

    def to_dict(self) -> dict:
        return {"category": self.category, "bbox": list(self.bbox), "note": self.note, "precision": self.precision}

    @classmethod
    def from_dict(cls, data: dict) -> "NegativeSample":
        return cls(
            category=data.get("category", ""),
            bbox=list(data.get("bbox", [])),
            note=data.get("note", ""),
            precision=data.get("precision", "approximate_visual"),
        )


@dataclass
class ImageVLMAnnotation:
    image_id: str
    filename: str
    width: int
    height: int
    sha256: str
    game_id: str
    instances: list[VLMInstance] = field(default_factory=list)
    negatives: list[NegativeSample] = field(default_factory=list)
    model_name: str = MODEL_NAME
    version: str = VLM_ANNOTATION_VERSION

    def to_dict(self) -> dict:
        return {
            "version": self.version,
            "model_name": self.model_name,
            "image_id": self.image_id,
            "filename": self.filename,
            "width": self.width,
            "height": self.height,
            "sha256": self.sha256,
            "game_id": self.game_id,
            "instances": [i.to_dict() for i in self.instances],
            "negatives": [n.to_dict() for n in self.negatives],
        }

    @classmethod
    def from_dict(cls, data: dict) -> "ImageVLMAnnotation":
        return cls(
            image_id=data.get("image_id", ""),
            filename=data.get("filename", ""),
            width=data.get("width", 0),
            height=data.get("height", 0),
            sha256=data.get("sha256", ""),
            game_id=data.get("game_id", ""),
            instances=[VLMInstance.from_dict(i) for i in data.get("instances", [])],
            negatives=[NegativeSample.from_dict(n) for n in data.get("negatives", [])],
            model_name=data.get("model_name", MODEL_NAME),
            version=data.get("version", VLM_ANNOTATION_VERSION),
        )


def _bbox_errors(bbox, width: int, height: int, label: str, is_glyph: bool = True) -> list[str]:
    errors: list[str] = []
    if not isinstance(bbox, (list, tuple)) or len(bbox) != 4:
        return [f"{label} 框必须是 [x, y, w, h]"]
    x, y, w, h = bbox
    if not all(isinstance(v, (int, float)) for v in (x, y, w, h)):
        return [f"{label} 框坐标必须为数字"]
    if w <= 0 or h <= 0:
        errors.append(f"{label} 框宽高必须为正数：{bbox}")
    if x < 0 or y < 0 or x + w > width or y + h > height:
        errors.append(f"{label} 框越界：{bbox} 超出 {width}x{height}")
    if not is_glyph:
        # 负样本不是牌点，尺寸不限于牌点范围：按钮可以宽 140、
        # 背面牌组可以宽 300、牌边可以窄 5、高 180，这些都是
        # 该类别的正常形状，不得用牌点尺寸门限误判为异常。
        return errors
    # 牌点框尺寸异常（宽松门限，只拦明显离谱的框，不拦
    # 视觉模型字母核心框偏小的情况；偏小由 JOKER 完整度检查另行标记）
    if w > 100 or h > 150:
        errors.append(f"{label} 框尺寸异常（过大）：{bbox}")
    if w < 10 or h < 10:
        errors.append(f"{label} 框尺寸异常（过小）：{bbox}")
    return errors


def _iou(a, b) -> float:
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    x0 = max(ax, bx)
    y0 = max(ay, by)
    x1 = min(ax + aw, bx + bw)
    y1 = min(ay + ah, by + bh)
    inter = max(0, x1 - x0) * max(0, y1 - y0)
    if inter == 0:
        return 0.0
    union = aw * ah + bw * bh - inter
    return inter / union if union else 0.0


def validate_instance(inst: VLMInstance, width: int, height: int) -> list[str]:
    """校验单个实例，返回问题清单；不修改实例本身。"""
    errors: list[str] = []
    if not inst.game_id or not inst.image_id or not inst.hand_id or not inst.entity_id:
        errors.append("字段缺失：game_id / image_id / hand_id / entity_id 不能为空")
    if inst.rank not in RANKS:
        errors.append(f"点数非法或缺失：{inst.rank}")
    if inst.suit not in SUITS:
        errors.append(f"花色非法或缺失：{inst.suit}")
    if inst.visibility not in (VISIBILITY_FULL, VISIBILITY_PARTIAL, VISIBILITY_INVISIBLE):
        errors.append(f"可见性非法：{inst.visibility}")
    if inst.review_status not in REVIEW_STATUSES:
        errors.append(f"复核状态非法（只能是 candidate / REVIEW）：{inst.review_status}")
    errors.extend(_bbox_errors(inst.glyph_bbox, width, height, f"实例 {inst.entity_id}"))
    # 大小王完整度检查：竖排条框高度明显小于 50 时，说明只框了顶部字母，
    # 不是完整竖排条，标记为不完整，不得当成完整大小王框。
    if inst.rank in ("大王", "小王") and len(inst.glyph_bbox) == 4 and inst.glyph_bbox[3] < 50:
        errors.append(f"实例 {inst.entity_id} 大小王框高度 {inst.glyph_bbox[3]} 小于 50，可能只框了顶部字母，非完整竖排条，需 REVIEW")
    if inst.visibility == VISIBILITY_PARTIAL and inst.review_status != REVIEW_NEEDED:
        errors.append(f"实例 {inst.entity_id} 部分遮挡却未标 REVIEW，需人工复核")
    return errors


def validate_image(ann: ImageVLMAnnotation, expected_sha256: str = "") -> dict:
    """校验整张图：字段、框、重复、哈希一致性；返回每实例错误和汇总。

    expected_sha256 为空时跳过哈希比对（调用方必须在报告里写明
    跳过原因）；不为空时，哈希不一致即为校验失败，不得静默通过。
    """
    per_instance: dict[str, list[str]] = {}
    for inst in ann.instances:
        per_instance[inst.entity_id] = validate_instance(inst, ann.width, ann.height)
    # 重复标注：同一 entity_id 出现两次，或两框 IoU > 0.8
    seen: dict[str, int] = {}
    for inst in ann.instances:
        if inst.entity_id in seen:
            per_instance[inst.entity_id].append(f"重复标注：entity_id {inst.entity_id} 出现多次")
        seen[inst.entity_id] = seen.get(inst.entity_id, 0) + 1
    for i in range(len(ann.instances)):
        for j in range(i + 1, len(ann.instances)):
            a = ann.instances[i]
            b = ann.instances[j]
            if len(a.glyph_bbox) == 4 and len(b.glyph_bbox) == 4 and _iou(a.glyph_bbox, b.glyph_bbox) > 0.8:
                per_instance[b.entity_id].append(f"重复标注：与 {a.entity_id} 的框 IoU > 0.8")
    # 负样本校验
    negative_errors: list[str] = []
    for idx, neg in enumerate(ann.negatives):
        if neg.category not in NEGATIVE_CATEGORIES:
            negative_errors.append(f"负样本 {idx} 类别非法：{neg.category}")
        negative_errors.extend(_bbox_errors(neg.bbox, ann.width, ann.height, f"负样本 {idx}", is_glyph=False))
    # 哈希一致性
    hash_errors: list[str] = []
    if expected_sha256 and ann.sha256 != expected_sha256:
        hash_errors.append(f"原图哈希不一致：标注里 {ann.sha256}，实测 {expected_sha256}")
    failures = sum(1 for errs in per_instance.values() if errs)
    return {
        "per_instance": per_instance,
        "negative_errors": negative_errors,
        "hash_errors": hash_errors,
        "coordinate_failures": failures,
        "total_instances": len(ann.instances),
    }


def build_validated(ann: ImageVLMAnnotation, validation: dict) -> dict:
    """生成校验后结果：原实例原样保留，只加 validation_errors 和
    必要的 review_status 升级（candidate -> REVIEW），绝不改框和点数。

    如果某实例已有 validation_errors，review_status 必须为 REVIEW；
    程序只做这个状态升级，不做其他静默修改。
    """
    instances = []
    for inst in ann.instances:
        d = inst.to_dict()
        errs = validation["per_instance"].get(inst.entity_id, [])
        d["validation_errors"] = list(errs)
        if errs and d["review_status"] != REVIEW_NEEDED:
            d["review_status"] = REVIEW_NEEDED
            d["validation_note"] = "程序校验发现问题，已将复核状态升级为 REVIEW；原框和原点数未修改"
        else:
            d["validation_note"] = ""
        instances.append(d)
    out = ann.to_dict()
    out["instances"] = instances
    out["validation"] = {
        "negative_errors": validation["negative_errors"],
        "hash_errors": validation["hash_errors"],
        "coordinate_failures": validation["coordinate_failures"],
        "total_instances": validation["total_instances"],
    }
    return out


def save_json(data: dict, path: str | Path) -> Path:
    out = Path(path)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    return out


def load_json(path: str | Path) -> dict:
    return json.loads(Path(path).read_text(encoding="utf-8"))


def stats_for_image(ann: ImageVLMAnnotation, validation: dict) -> dict:
    """每张图的统计：可标注牌数、REVIEW 数、负样本数、大小王数、坐标校验失败数。

    REVIEW 数按 validated 后的状态计（即原始 REVIEW 加校验升级的 REVIEW），
    报告里必须同时写明原始 REVIEW 数和校验升级数，不能只报合计。
    """
    raw_review = sum(1 for i in ann.instances if i.review_status == REVIEW_NEEDED)
    validated_review = sum(
        1 for inst in ann.instances
        if inst.review_status == REVIEW_NEEDED or validation["per_instance"].get(inst.entity_id)
    )
    return {
        "image_id": ann.image_id,
        "filename": ann.filename,
        "game_id": ann.game_id,
        "annotatable_count": len(ann.instances),
        "review_count_validated": validated_review,
        "review_count_raw": raw_review,
        "review_count_upgraded_by_validation": validated_review - raw_review,
        "negative_count": len(ann.negatives),
        "joker_big_count": sum(1 for i in ann.instances if i.rank == "大王"),
        "joker_small_count": sum(1 for i in ann.instances if i.rank == "小王"),
        "coordinate_failures": validation["coordinate_failures"],
        "negative_errors": len(validation["negative_errors"]),
        "hash_errors": len(validation["hash_errors"]),
    }
