"""Task 5.1 第二步A：视觉标注的保存、可视化和质量报告工具。

本工具只做校验、保存、可视化和质量报告，不做模板库、
不算模板分数曲线、不改定位器和门限、不接点数识别管线、
不接自动扣牌、不进 Task 7。

可视化颜色（预览图上区分三类）：
- 正样本 candidate：绿色框，标签为点数。
- REVIEW 样本：黄色框，标签为点数 + REVIEW。
- 负样本：红色框，标签为类别。
预览图画在原图的副本上，原图文件不修改；保存预览图后，
调用方可重算原图 SHA-256 核对一致性。
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from tracking.dedup import file_sha256
from vision.image_io import read_image, write_image
from vision.vlm_annotation import (
    ImageVLMAnnotation,
    build_validated,
    save_json,
    stats_for_image,
    validate_image,
)

__all__ = ["visualize_preview", "process_image", "summarize"]


def visualize_preview(ann: ImageVLMAnnotation, validated: dict, image_path: str | Path, out_path: str | Path) -> Path:
    """在原图副本上画框并保存预览图；原图不修改。"""
    import cv2

    img = read_image(image_path, cv2.IMREAD_COLOR)
    # validated 实例按 entity_id 查 validation_errors，决定颜色
    val_map = {inst["entity_id"]: inst for inst in validated["instances"]}
    for inst in ann.instances:
        x, y, w, h = [int(v) for v in inst.glyph_bbox]
        is_review = val_map.get(inst.entity_id, {}).get("review_status") == "REVIEW"
        color = (0, 255, 255) if is_review else (0, 255, 0)  # 黄 / 绿（BGR）
        cv2.rectangle(img, (x, y), (x + w, y + h), color, 2)
        label = f"{inst.rank}{' REVIEW' if is_review else ''}"
        cv2.putText(img, label, (x, max(0, y - 4)), cv2.FONT_HERSHEY_SIMPLEX, 0.5, color, 1, cv2.LINE_AA)
    for neg in ann.negatives:
        x, y, w, h = [int(v) for v in neg.bbox]
        cv2.rectangle(img, (x, y), (x + w, y + h), (0, 0, 255), 2)
        cv2.putText(img, f"NEG:{neg.category}", (x, max(0, y - 4)), cv2.FONT_HERSHEY_SIMPLEX, 0.5, (0, 0, 255), 1, cv2.LINE_AA)
    out = Path(out_path)
    out.parent.mkdir(parents=True, exist_ok=True)
    write_image(out, img)
    return out


def process_image(ann: ImageVLMAnnotation, image_path: str | Path, raw_dir: str | Path, validated_dir: str | Path, preview_dir: str | Path) -> dict:
    """处理一张图：原始与校验后分开保存、可视化、统计。

    raw 文件就是模型原始输出原样（调用方传入的 ann），
    不加 validation 字段、不改框和点数；
    validated 文件是 raw 的副本加 validation_errors 和状态升级，
    两者分开保存，便于对照原始输出是否被静默修改。
    """
    image_path = Path(image_path)
    sha_before = file_sha256(image_path)
    # 原始保存：原样
    raw_path = save_json(ann.to_dict(), Path(raw_dir) / f"{ann.image_id}_raw.json")
    # 校验：用实测 SHA 比对标注里的 SHA
    validation = validate_image(ann, expected_sha256=sha_before)
    validated = build_validated(ann, validation)
    validated_path = save_json(validated, Path(validated_dir) / f"{ann.image_id}_validated.json")
    preview_path = visualize_preview(ann, validated, image_path, Path(preview_dir) / f"{ann.image_id}_preview.png")
    sha_after = file_sha256(image_path)
    if sha_before != sha_after:
        raise RuntimeError(f"原图在处理中被修改：{image_path}")
    stats = stats_for_image(ann, validation)
    stats["raw_path"] = str(raw_path)
    stats["validated_path"] = str(validated_path)
    stats["preview_path"] = str(preview_path)
    stats["sha256_checked"] = sha_before == ann.sha256
    return stats


def summarize(stats_list: list[dict]) -> dict:
    """汇总 3 张图的统计，同时按牌局分层（不只报合计）。"""
    by_game: dict[str, dict] = {}
    for s in stats_list:
        g = by_game.setdefault(s["game_id"], {
            "images": 0, "annotatable": 0, "review": 0, "negatives": 0,
            "joker_big": 0, "joker_small": 0, "coordinate_failures": 0,
        })
        g["images"] += 1
        g["annotatable"] += s["annotatable_count"]
        g["review"] += s["review_count_validated"]
        g["negatives"] += s["negative_count"]
        g["joker_big"] += s["joker_big_count"]
        g["joker_small"] += s["joker_small_count"]
        g["coordinate_failures"] += s["coordinate_failures"]
    total = {
        "images": len(stats_list),
        "annotatable": sum(s["annotatable_count"] for s in stats_list),
        "review": sum(s["review_count_validated"] for s in stats_list),
        "negatives": sum(s["negative_count"] for s in stats_list),
        "joker_big": sum(s["joker_big_count"] for s in stats_list),
        "joker_small": sum(s["joker_small_count"] for s in stats_list),
        "coordinate_failures": sum(s["coordinate_failures"] for s in stats_list),
    }
    return {"by_game": by_game, "total": total, "per_image": stats_list}
