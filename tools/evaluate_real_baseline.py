"""真实截图识别评估基线。

本工具只回答三个问题（评估，不要求识别达标）：
1. 哪些输入与标注具备可核验的评估资格？
2. 当前识别管线实际输出什么，哪些条目需要人工复核？
3. 哪些结论有证据，哪些只能标为待核实？

约束：
- 只用现有 RecognitionPipeline().recognize 默认参数，不改模型/模板/
  检测器/分类器/预处理/阈值/图片/标注。
- 机器/半自动候选标注不得当人工真值。
- 正式评分功能本轮未实现；正式资格与工具能力分别记录。
- 多重集匹配只比较数量与点数，不证明逐牌位置正确。
- 模板分数不是概率，0.90 门限不代表 90% 正确概率。

正式入口（必须从工程根目录运行，避免仅脚本方式导入时找不到 vision 包）：

    & "D:\\doudizhu-counter\\.venv\\Scripts\\python.exe" -B -m tools.evaluate_real_baseline "<全新的输出目录>"

输出目录必须不存在；命令与退出码由实际启动进程的调用方记录，本工具不
在产物中伪造 exit_code。
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import platform
import sys
import time
from collections import Counter
from datetime import datetime
from pathlib import Path
from typing import Callable, Iterable, Optional, Sequence

import cv2
import numpy as np

VALID_RANKS = ["大王", "小王", "2", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "3"]
_RANK_ALIASES = {
    "大王": "大王", "大": "大王", "BJ": "大王", "bj": "大王",
    "小王": "小王", "小": "小王", "SJ": "小王", "sj": "小王",
}
_STATUS_COLORS = {"CONFIRMED": (0, 180, 0), "REVIEW": (0, 140, 255), "FAILED": (0, 0, 255)}

OFFICIAL_COMMAND = (
    '& "D:\\doudizhu-counter\\.venv\\Scripts\\python.exe" '
    '-B -m tools.evaluate_real_baseline "<全新的输出目录>"'
)
EXIT_OUTPUT_EXISTS = 2
EXIT_INTEGRITY_CHANGED = 4


# ---------- 纯函数（指标 / 序列化 / 资格） ----------

def normalize_rank(rank) -> Optional[str]:
    if rank is None:
        return None
    s = str(rank).strip()
    if s in _RANK_ALIASES:
        return _RANK_ALIASES[s]
    if s in VALID_RANKS:
        return s
    return None


def normalize_rank_entries(entries: Iterable) -> tuple[list[str], list[dict]]:
    """返回可标准化牌点与全部无法标准化条目；原始值永不丢失。"""
    normalized: list[str] = []
    invalid: list[dict] = []
    for index, entry in enumerate(entries):
        raw = entry.get("rank") if isinstance(entry, dict) else entry
        rank = normalize_rank(raw)
        if rank is None:
            invalid.append({
                "index": index,
                "raw": raw,
                "reason": "无法标准化为工程合法牌点；保留原始值，拒绝正式评分",
            })
        else:
            normalized.append(rank)
    return normalized, invalid


def multiset_counts(ranks: Iterable) -> dict[str, int]:
    counts: dict[str, int] = {}
    for r in ranks:
        n = normalize_rank(r)
        if n is not None:
            counts[n] = counts.get(n, 0) + 1
    return counts


def compute_multiset_metrics(truth_counts, pred_counts) -> dict:
    """多重集指标：TP=各点数 min(预测,真值) 之和；零分母写 null。"""
    truth = dict(truth_counts)
    pred = dict(pred_counts)
    tp = sum(min(truth.get(r, 0), pred.get(r, 0)) for r in set(truth) | set(pred))
    fp = sum(pred.values()) - tp
    fn = sum(truth.values()) - tp
    precision = tp / (tp + fp) if (tp + fp) > 0 else None
    recall = tp / (tp + fn) if (tp + fn) > 0 else None
    f1 = (2 * tp) / (2 * tp + fp + fn) if (2 * tp + fp + fn) > 0 else None
    return {
        "tp": tp, "fp": fp, "fn": fn,
        "precision": precision, "recall": recall, "f1": f1,
        "complete": (fp == 0 and fn == 0),
    }


def sanitize_for_json(obj):
    """把 NaN/Inf 转成字符串令牌，保证标准 JSON 可读写。"""
    if isinstance(obj, np.floating):
        v = float(obj)
        if math.isnan(v):
            return "NaN"
        if v == math.inf:
            return "Infinity"
        if v == -math.inf:
            return "-Infinity"
        return v
    if isinstance(obj, np.integer):
        return int(obj)
    if isinstance(obj, np.bool_):
        return bool(obj)
    if isinstance(obj, np.ndarray):
        return [sanitize_for_json(x) for x in obj.tolist()]
    if isinstance(obj, float):
        if math.isnan(obj):
            return "NaN"
        if obj == math.inf:
            return "Infinity"
        if obj == -math.inf:
            return "-Infinity"
        return obj
    if isinstance(obj, Path):
        return str(obj)
    if isinstance(obj, dict):
        return {str(k): sanitize_for_json(v) for k, v in obj.items()}
    if isinstance(obj, (list, tuple)):
        return [sanitize_for_json(v) for v in obj]
    return obj


def is_hash_consistent(ann_sha256, image_sha256) -> bool:
    if ann_sha256 is None or image_sha256 is None:
        return False
    a, b = str(ann_sha256).strip(), str(image_sha256).strip()
    return bool(a) and bool(b) and a.lower() == b.lower()


def is_valid_sha256(value) -> bool:
    if not isinstance(value, str):
        return False
    s = value.strip().lower()
    return len(s) == 64 and all(c in "0123456789abcdef" for c in s)


def _safe_int(value) -> Optional[int]:
    if value is None or isinstance(value, bool):
        return None
    try:
        return int(value)
    except (TypeError, ValueError, OverflowError):
        return None


def is_dimension_consistent(ann_w, ann_h, img_w, img_h) -> bool:
    w1, h1 = _safe_int(ann_w), _safe_int(ann_h)
    w2, h2 = _safe_int(img_w), _safe_int(img_h)
    if None in (w1, h1, w2, h2):
        return False
    if min(w1, h1, w2, h2) <= 0:
        return False
    return w1 == w2 and h1 == h2


def _reason_list(value) -> list:
    if value is None or value is False:
        return []
    if isinstance(value, (list, tuple)):
        return list(value)
    return [value]


def _short_reason(item) -> str:
    if isinstance(item, dict):
        pieces = []
        for key in ("id", "entity_id", "record_id", "field", "status", "reason"):
            if item.get(key) not in (None, ""):
                pieces.append(f"{key}={item.get(key)}")
        return ", ".join(pieces) or json.dumps(item, ensure_ascii=False)
    return str(item)


def assess_eligibility(meta: dict) -> dict:
    """按证据字段判定资格；复核/争议/未知 scope 保守阻断正式资格。"""
    coverage = meta.get("coverage") if isinstance(meta.get("coverage"), dict) else {}
    full_coverage = bool(meta.get("has_full_coverage", coverage.get("full_image", False)))
    has_rank = bool(meta.get("has_rank_list", False))
    has_boxes = bool(meta.get("has_per_card_boxes", False))
    annotation_present = bool(meta.get("annotation_present", has_rank or has_boxes))
    annotation_parse_ok = bool(meta.get("annotation_parse_ok", annotation_present))
    invalid_ranks = list(meta.get("invalid_ranks") or [])
    unresolved = _reason_list(meta.get("unresolved_disputes"))
    legacy_review = bool(meta.get("has_review_or_uncertain", False))
    rank_truth_uncertain = bool(meta.get("rank_truth_uncertain", False))
    box_truth_uncertain = bool(meta.get("box_truth_uncertain", False))
    unknown_uncertainty = bool(meta.get("unknown_uncertainty", False))
    review_uncertain = bool(legacy_review or unknown_uncertainty)

    human = bool(meta.get("has_human_confirmation", False))
    if meta.get("human_confirmation_status") == "存在明确人工确认依据":
        human = True
    human_full = bool(meta.get("has_full_human_confirmation", False))
    evaluation_regions = [str(x).strip().lower() for x in (meta.get("evaluation_regions") or [])]
    confirmed_regions = [str(x).strip().lower() for x in (meta.get("confirmed_regions") or [])]
    human_scope_match = bool(
        human and (human_full or (evaluation_regions and set(evaluation_regions) & set(confirmed_regions)))
    )

    sha_raw = meta.get("sha256_consistent", meta.get("hash_match"))
    dim_raw = meta.get("dimension_consistent", meta.get("dimension_match"))
    sha_ok = sha_raw is True
    dim_ok = dim_raw is True

    reasons: list[str] = []
    if not annotation_present:
        reasons.append("标注文件缺失")
    elif not annotation_parse_ok:
        reasons.append("标注文件无法解析")
    if sha_raw is None:
        reasons.append("标注未提供可核验的图片哈希")
    elif not sha_ok:
        reasons.append("标注哈希缺失、非法或与截图不一致")
    if dim_raw is None:
        reasons.append("标注未提供可核验的尺寸")
    elif not dim_ok:
        reasons.append("标注尺寸缺失、非法或与截图不一致")
    if not human:
        reasons.append("未找到人工确认依据")
    elif not human_scope_match:
        reasons.append("人工确认作用域未覆盖当前评估区域")
    if unresolved:
        reasons.append("存在未解决争议：" + "；".join(_short_reason(x) for x in unresolved))
    if review_uncertain:
        reasons.append("存在未解决的复核/不确定状态，不能获得正式资格")
    if rank_truth_uncertain:
        reasons.append("点数真值仍不确定，不能获得正式资格")
    if box_truth_uncertain:
        reasons.append("逐牌框/定位信息不确定：阻断定位评分，不自动否定已确认牌点多重集")
    if invalid_ranks:
        reasons.append("存在无法标准化牌点：" + "；".join(
            f"{item.get('raw')!r}({item.get('reason', '无原因')})" for item in invalid_ranks
        ))
    if not has_rank and not has_boxes:
        reasons.append("没有可用于对照的点数列表或逐牌框")
    if human and annotation_present and not full_coverage:
        reasons.append("覆盖范围仅为局部区域，不能当作整图覆盖")
    if human and full_coverage and not human_full:
        reasons.append("整图覆盖存在，但人工确认只覆盖局部区域")

    truth_base_ok = bool(
        annotation_present and annotation_parse_ok and sha_ok and dim_ok
        and (has_rank or has_boxes) and not invalid_ranks
    )
    data_ok = bool(truth_base_ok and not unresolved and not review_uncertain and not rank_truth_uncertain)
    if not data_ok:
        if truth_base_ok and (unresolved or review_uncertain or rank_truth_uncertain):
            level = "manual_review_required"
        else:
            level = "not_scorable"
    elif human:
        if full_coverage and human_full:
            level = "formal_truth"
        elif human_scope_match:
            level = "formal_partial"
        else:
            level = "manual_review_required"
    else:
        level = "machine_reference"

    formal = level in ("formal_truth", "formal_partial")
    rank_multiset_formal = bool(formal and has_rank)
    localization_formal = bool(formal and has_boxes and not box_truth_uncertain and not unknown_uncertainty)
    diagnosis_ok = bool(
        annotation_present and annotation_parse_ok and sha_ok and dim_ok
        and (has_rank or has_boxes)
    )
    return {
        "level": level,
        "reasons": reasons,
        "eligible_for_formal_score": formal,
        "eligible_for_whole_image_formal_score": level == "formal_truth",
        "rank_multiset_formal_eligible": rank_multiset_formal,
        "localization_formal_eligible": localization_formal,
        "diagnostic_allowed": diagnosis_ok,
        "coverage": coverage or {
            "declared_regions": [],
            "full_image": full_coverage,
            "scope": "full_image" if full_coverage else "unknown",
        },
        "evaluation_regions": evaluation_regions,
        "confirmed_regions": confirmed_regions,
        "human_scope_match": human_scope_match,
        "human_full_scope": human_full,
        "has_review_or_uncertain": bool(review_uncertain or rank_truth_uncertain),
        "rank_truth_uncertain": rank_truth_uncertain,
        "box_truth_uncertain": box_truth_uncertain,
        "unknown_uncertainty": unknown_uncertainty,
        "unresolved_disputes": unresolved,
        "invalid_ranks": invalid_ranks,
    }


def has_formal_truth(eligibilities, include_partial: bool = False) -> bool:
    allowed = ("formal_truth", "formal_partial") if include_partial else ("formal_truth",)
    return any(e.get("level") in allowed for e in eligibilities)


def has_formal_region_truth(eligibilities) -> bool:
    return any(e.get("level") in ("formal_truth", "formal_partial") for e in eligibilities)


def match_boxes_one_to_one(pred_boxes, truth_boxes, iou_threshold: float = 0.5) -> list:
    """确定性一对一空间匹配：先空间后点数，返回 (pred_idx, truth_idx, iou)。"""
    def _iou(a, b):
        ax, ay, aw, ah = a
        bx, by, bw, bh = b
        x0 = max(ax, bx)
        y0 = max(ay, by)
        x1 = min(ax + aw, bx + bw)
        y1 = min(ay + ah, by + bh)
        inter = max(0, x1 - x0) * max(0, y1 - y0)
        union = aw * ah + bw * bh - inter
        return inter / union if union else 0.0

    order = sorted(range(len(pred_boxes)), key=lambda i: (pred_boxes[i][1], pred_boxes[i][0]))
    used = set()
    matches = []
    for pi in order:
        best = None
        for ti in range(len(truth_boxes)):
            if ti in used:
                continue
            v = _iou(pred_boxes[pi], truth_boxes[ti])
            if v >= iou_threshold and (best is None or v > best[0]):
                best = (v, ti)
        if best is not None:
            matches.append((pi, best[1], best[0]))
            used.add(best[1])
    return matches


def count_results_by_status(result: dict) -> dict:
    counts = {"CONFIRMED": 0, "REVIEW": 0, "FAILED": 0}
    for item in result.get("results", []):
        s = item.get("status")
        if s in counts:
            counts[s] += 1
    return counts


def run_one(image_path, recognize_fn) -> dict:
    rec = {
        "image_path": str(image_path), "ok": False, "ran": True, "exception": None,
        "elapsed_seconds": None, "result": None,
    }
    t0 = time.perf_counter()
    try:
        pr = recognize_fn(str(image_path))
        result = pr.to_dict()
        rec["ok"] = True
        rec["result"] = sanitize_for_json(result)
        rec["_raw"] = pr
    except Exception as exc:
        rec["exception"] = f"{type(exc).__name__}: {exc}"
    finally:
        rec["elapsed_seconds"] = time.perf_counter() - t0
    return rec


def summarize_results(runs: Sequence[dict]) -> dict:
    total = len(runs)
    ok = sum(1 for r in runs if r["ok"])
    failed = total - ok
    not_run = sum(1 for r in runs if r.get("ran") is False)
    confirmed = review = failed_status = dropped = empty_output = 0
    for r in runs:
        if r["ok"]:
            res = r["result"]
            c = count_results_by_status(res)
            confirmed += c["CONFIRMED"]
            review += c["REVIEW"]
            failed_status += c["FAILED"]
            dropped += int(res.get("boxes_dropped", 0) or 0)
            if len(res.get("results", [])) == 0 and int(res.get("boxes_dropped", 0) or 0) == 0:
                empty_output += 1
    return {
        "total": total, "ok": ok, "failed": failed, "not_run": not_run,
        "empty_output": empty_output,
        "confirmed": confirmed, "review": review, "failed_status": failed_status,
        "dropped": dropped,
    }


# ---------- 数据读写辅助 ----------

def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _read_dims(path: Path) -> Optional[tuple[int, int]]:
    try:
        arr = np.frombuffer(path.read_bytes(), np.uint8)
        img = cv2.imdecode(arr, cv2.IMREAD_COLOR)
    except Exception:
        return None
    if img is None:
        return None
    return (int(img.shape[1]), int(img.shape[0]))


def _load_annotation(ann_path: Path) -> Optional[dict]:
    if not ann_path.exists():
        return None
    return json.loads(ann_path.read_text(encoding="utf-8"))


def _hash_reason(declared, actual) -> Optional[str]:
    if declared in (None, ""):
        return "标注未提供 sha256 哈希字段"
    if not is_valid_sha256(declared):
        return "标注 sha256 哈希字段格式非法"
    if actual in (None, ""):
        return "输入图片无法读取哈希"
    if not is_valid_sha256(actual):
        return "输入图片哈希格式非法"
    if not is_hash_consistent(declared, actual):
        return "标注 sha256 哈希与输入图片不一致"
    return None


def _dimension_reason(ann_w, ann_h, img_w, img_h) -> Optional[str]:
    aw, ah = _safe_int(ann_w), _safe_int(ann_h)
    iw, ih = _safe_int(img_w), _safe_int(img_h)
    if aw is None or ah is None:
        return "标注 width/height 缺失或非法"
    if aw <= 0 or ah <= 0:
        return "标注 width/height 非正数"
    if iw is None or ih is None:
        return "输入图片无法读取有效尺寸"
    if aw != iw or ah != ih:
        return f"标注尺寸 {aw}x{ah} 与图片尺寸 {iw}x{ih} 不一致"
    return None


_AUTO_IDENTITY_TOKENS = (
    "model", "machine", "vlm", "muse", "automatic", "automation", "auto-review", "auto_",
    "algorithm", "gpt", "llm", "system", "bot", "robot", "service", "script",
    "cron", "daemon", "scheduled", "rpa", "api",
    "模型", "机器", "自动", "算法", "系统", "机器人", "服务", "脚本",
)
_HUMAN_IDENTITY_VALUES = {
    "human", "manual", "user", "operator", "person",
    "human_reviewer", "human_review", "human_confirmation", "human_confirmed",
    "human_verified", "human_reviewed", "human_ui", "human_source",
    "human_labeler", "human_annotator",
    "manual_reviewer", "manual_review", "manual_confirmation", "manual_confirmed",
    "manual_verified", "manual_reviewed", "manual_labeler", "manual_annotator",
    "reviewer_human",
    "人工", "用户", "人工复核", "人工确认", "人工审核",
}
_IDENTITY_DECLARATION_FIELDS = (
    "reviewer_type", "actor_type", "identity_type", "confirmation_source",
    "source_type", "identity_source", "provenance_type",
)


def _contains_auto_identity(value) -> bool:
    text = str(value or "").strip().lower()
    return bool(text) and any(token in text for token in _AUTO_IDENTITY_TOKENS)


def _normalize_identity_value(value) -> str:
    text = str(value or "").strip().lower().replace("-", "_").replace(" ", "_")
    while "__" in text:
        text = text.replace("__", "_")
    return text.strip("_")


def _is_explicit_human_identity(value) -> bool:
    text = _normalize_identity_value(value)
    return bool(text) and not _contains_auto_identity(text) and text in _HUMAN_IDENTITY_VALUES


def _human_actor(record: dict) -> tuple[Optional[str], Optional[str], Optional[str], Optional[str]]:
    """返回 (actor, identity_field, identity_type, rejection_reason)。

    必须存在显式人工身份类型/来源；身份字段中的名字本身不构成人工证据。
    """
    declarations = [
        (field, str(record.get(field)).strip())
        for field in _IDENTITY_DECLARATION_FIELDS
        if record.get(field) not in (None, "")
    ]
    if not declarations:
        return None, None, None, "缺少明确的人工身份类型或人工确认来源，身份字段值本身不足以证明人工"

    for field, value in declarations:
        if _contains_auto_identity(value):
            return None, field, value, f"{field} 明确为自动来源：{value}"

    human_declarations = [(field, value) for field, value in declarations if _is_explicit_human_identity(value)]
    if not human_declarations:
        declared = "；".join(f"{field}={value}" for field, value in declarations)
        return None, declarations[0][0], declarations[0][1], f"身份类型/来源未明确为人工：{declared}"

    identity_field, identity_type = human_declarations[0]
    actor_candidates = []
    for field in ("confirmed_by", "user", "operator", "actor", "reviewer"):
        value = record.get(field)
        if value not in (None, ""):
            actor_candidates.append((field, str(value).strip()))

    for field, actor_text in actor_candidates:
        if _contains_auto_identity(actor_text):
            return None, field, identity_type, f"{field} 指向自动来源：{actor_text}"
    if actor_candidates:
        field, actor_text = actor_candidates[0]
        return actor_text, field, identity_type, None
    return None, identity_field, identity_type, "已声明人工身份类型，但缺少可追溯的身份字段值"


def _scope_regions(scope, coverage_regions: Sequence[str]) -> tuple[bool, list[str], str, Any]:
    """严格解析确认 scope；缺失/未知不扩展为全部区域。"""
    known = {"hand", "table", "top"} | {str(x).strip().lower() for x in (coverage_regions or [])}

    def normalize(token) -> Optional[str]:
        text = str(token or "").strip().lower()
        if text.startswith("regions."):
            text = text[len("regions."):]
        return text if text in known else None

    if scope in (None, "", [], {}):
        return False, [], "missing", scope
    if isinstance(scope, str):
        text = scope.strip().lower()
        if text in {"full_image", "whole_image", "image", "整图", "全图"}:
            return True, [], "declared", scope
        parts = [p for p in text.replace("；", ",").replace(";", ",").replace("，", ",").split(",") if p.strip()]
        normalized = [normalize(p) for p in parts]
        if parts and all(normalized):
            return False, sorted(set(normalized)), "declared", scope
        return False, [], "unrecognized", scope
    if isinstance(scope, (list, tuple)):
        normalized = [normalize(x) for x in scope]
        if scope and all(normalized):
            return False, sorted(set(normalized)), "declared", scope
        return False, [], "incomplete" if not scope else "unrecognized", scope
    if isinstance(scope, dict):
        if scope.get("full_image") is True:
            return True, [], "declared", scope
        raw_regions = scope.get("regions", scope.get("region"))
        if raw_regions is None:
            truthy_regions = [
                key for key, value in scope.items()
                if value is True and normalize(key) is not None
            ]
            if truthy_regions:
                return False, sorted(set(truthy_regions)), "declared", scope
            return False, [], "incomplete", scope
        if isinstance(raw_regions, str):
            raw_regions = [raw_regions]
        if not isinstance(raw_regions, (list, tuple)) or not raw_regions:
            return False, [], "incomplete", scope
        normalized = [normalize(x) for x in raw_regions]
        if all(normalized):
            return False, sorted(set(normalized)), "declared", scope
        return False, [], "unrecognized", scope
    return False, [], "unrecognized", scope


def _find_human_confirmation(
    annotation: dict,
    coverage_regions: Sequence[str],
    evaluation_regions: Sequence[str] = ("hand",),
) -> dict:
    """只接受明确人工动作 + 可追溯人工身份；scope 严格按记录声明，不推断扩大。"""
    records: list[dict] = []
    rejected: list[dict] = []
    targets = [str(x).strip().lower() for x in (evaluation_regions or [])]

    def reject(field_path: str, record: dict, reason: str) -> None:
        rejected.append({
            "field_path": field_path,
            "record_id": (record.get("record_id") or record.get("confirmation_id")
                          or record.get("entity_id") or record.get("screenshot_id")),
            "reason": reason,
            "reviewer": record.get("reviewer"),
            "reviewer_type": record.get("reviewer_type") or record.get("actor_type")
            or record.get("identity_type") or record.get("confirmation_source"),
        })

    def add(record, field_path: str):
        if record is None:
            return
        if not isinstance(record, dict):
            reject(field_path, {}, "确认记录不是对象")
            return
        status = str(record.get("status") or record.get("confirmation_status") or "").strip().lower()
        action = str(record.get("action") or "").strip().lower()
        action_ok = (
            record.get("confirmed") is True
            or status in {"human_confirmed", "confirmed_by_human", "confirmed", "accepted_by_human"}
            or action in {"confirm", "confirmed", "approve", "approved"}
        )
        if not action_ok:
            reject(field_path, record, "缺少明确的人工确认动作")
            return
        actor, identity_field, identity_type, actor_error = _human_actor(record)
        if actor_error:
            reject(field_path, record, actor_error)
            return
        scope_status, regions, scope_state, scope_raw = _scope_regions(
            record.get("scope"), coverage_regions
        )
        full = scope_status
        applies = bool(full or (targets and any(region in targets for region in regions)))
        records.append({
            "field_path": field_path,
            "record_id": (record.get("record_id") or record.get("confirmation_id")
                          or record.get("entity_id") or record.get("screenshot_id")),
            "confirmed_by": actor,
            "identity_field": identity_field,
            "identity_type": identity_type,
            "confirmed_at": record.get("confirmed_at") or record.get("review_date"),
            "scope": "full_image" if full else ("regions" if scope_state == "declared" else "unknown"),
            "scope_status": scope_state,
            "scope_raw": scope_raw,
            "regions": regions,
            "target_evaluation_regions": targets,
            "applies_to_target": applies,
        })

    hc = annotation.get("human_confirmation")
    if isinstance(hc, list):
        for i, rec in enumerate(hc):
            add(rec, f"human_confirmation[{i}]")
    else:
        add(hc, "human_confirmation")

    for key in ("human_confirmations", "confirmations"):
        value = annotation.get(key)
        if isinstance(value, list):
            for i, rec in enumerate(value):
                add(rec, f"{key}[{i}]")

    review_records = annotation.get("review_records")
    if isinstance(review_records, list):
        for i, rec in enumerate(review_records):
            add(rec, f"review_records[{i}]")

    top_record = {
        "confirmed": annotation.get("human_confirmed") is True,
        "confirmed_by": annotation.get("confirmed_by"),
        "reviewer": annotation.get("reviewer"),
        "reviewer_type": annotation.get("reviewer_type"),
        "actor_type": annotation.get("actor_type"),
        "identity_type": annotation.get("identity_type"),
        "confirmation_source": annotation.get("confirmation_source"),
        "source_type": annotation.get("source_type"),
        "scope": annotation.get("confirmation_scope"),
        "record_id": annotation.get("confirmation_id"),
    }
    if top_record.get("confirmed") or any(
        top_record.get(key) not in (None, "") for key in (
            "confirmed_by", "reviewer", "reviewer_type", "confirmation_source", "scope"
        )
    ):
        add(top_record, "human_confirmed/confirmed_by")

    status = str(annotation.get("review_status") or annotation.get("confirmation_status") or "").lower()
    if status in {"human_confirmed", "confirmed_by_human", "accepted_by_human"}:
        add({
            "status": status,
            "reviewer": annotation.get("reviewer"),
            "reviewer_type": annotation.get("reviewer_type"),
            "actor_type": annotation.get("actor_type"),
            "identity_type": annotation.get("identity_type"),
            "confirmed_by": annotation.get("confirmed_by"),
            "confirmation_source": annotation.get("confirmation_source"),
            "source_type": annotation.get("source_type"),
            "scope": annotation.get("confirmation_scope"),
            "record_id": annotation.get("confirmation_id"),
        }, "review_status/confirmation_status")

    full_confirmed = any(r["scope"] == "full_image" for r in records)
    confirmed_regions = sorted({reg for r in records if r["scope"] == "regions" for reg in r["regions"]})
    unresolved_scopes = [r for r in records if r["scope_status"] in ("missing", "unrecognized", "incomplete")]
    if records:
        status_text = "存在明确人工确认依据"
        reason = f"找到 {len(records)} 条身份可追溯的人工确认记录"
    else:
        status_text = "未找到人工确认依据"
        reason = (
            "未找到同时具备确认动作与可追溯人工身份的记录"
            if not rejected else
            "候选确认记录均被拒绝：" + "；".join(x["reason"] for x in rejected)
        )
    return {
        "found": bool(records),
        "status": status_text,
        "reason": reason,
        "records": records,
        "rejected_records": rejected,
        "full_image_confirmed": full_confirmed,
        "confirmed_regions": confirmed_regions,
        "target_evaluation_regions": targets,
        "scope_unresolved": bool(unresolved_scopes),
        "unresolved_scope_records": unresolved_scopes,
        "searched_fields": [
            "human_confirmation", "human_confirmations", "confirmations", "review_records",
            "human_confirmed", "confirmed_by", "reviewer", "reviewer_type",
            "confirmation_source", "review_status", "confirmation_status", "scope",
        ],
        "filename_inference_used": False,
    }


def _find_machine_evidence(annotation: dict) -> dict:
    evidence = []
    machine_tokens = ("machine", "model", "vlm", "automatic", "auto", "muse", "机器", "模型", "自动", "候选")
    for field in ("source_type", "generated_by", "model_name", "model", "annotation_source", "provenance", "generator"):
        value = annotation.get(field)
        if value not in (None, ""):
            text = str(value).lower()
            if field in {"model_name", "model", "generated_by", "generator"} or any(t in text for t in machine_tokens):
                evidence.append({"field": field, "value": value})
    notes = annotation.get("notes")
    if notes and any(t in str(notes) for t in ("机器", "模型", "VLM", "候选", "自动")):
        evidence.append({"field": "notes", "value": notes})
    return {
        "recorded": bool(evidence),
        "status": "明确记录为机器标注" if evidence else "未明确记录机器来源",
        "evidence": evidence,
    }


def _find_unresolved_disputes(annotation: dict) -> list[dict]:
    disputes: list[dict] = []
    for key in ("unresolved_disputes", "disputes", "conflicts"):
        value = annotation.get(key)
        if isinstance(value, list):
            for i, item in enumerate(value):
                if isinstance(item, dict):
                    status = str(item.get("status", "")).lower()
                    resolved = item.get("resolved")
                    if (
                        status in {"open", "unresolved", "pending", "disputed"}
                        or resolved is False
                        or (resolved is None and status not in {"resolved", "closed", "accepted"})
                    ):
                        disputes.append({"field": f"{key}[{i}]", **item})
                else:
                    disputes.append({"field": f"{key}[{i}]", "reason": str(item), "status": "unresolved"})
    top_status = str(annotation.get("review_status") or "").lower()
    if top_status in {"review", "unresolved", "disputed", "label_wrong"}:
        disputes.append({"field": "review_status", "status": top_status, "reason": "顶层复核状态未解决"})
    glyphs = annotation.get("glyphs")
    if isinstance(glyphs, list):
        for i, glyph in enumerate(glyphs):
            if isinstance(glyph, dict):
                status = str(glyph.get("review_status") or "").lower()
                if status in {"review", "unresolved", "disputed", "label_wrong"}:
                    disputes.append({
                        "field": f"glyphs[{i}].review_status",
                        "status": status,
                        "record_id": glyph.get("entity_id") or glyph.get("id"),
                    })
    return disputes


def _find_uncertainties(annotation: dict, invalid_ranks: list[dict]) -> list[dict]:
    out: list[dict] = []
    notes = str(annotation.get("notes") or "")
    if any(token in notes for token in ("待", "需用户确认", "需人工", "未确认", "pending")):
        out.append({"field": "notes", "reason": notes})
    glyphs = annotation.get("glyphs")
    if isinstance(glyphs, list):
        pending_boxes = [i for i, g in enumerate(glyphs)
                         if isinstance(g, dict) and str(g.get("center_precision", "")).lower() == "pending"]
        if pending_boxes:
            out.append({
                "field": "glyphs[].center_precision",
                "reason": f"{len(pending_boxes)} 个牌点缺少可核验的逐牌框中心",
            })
        partial = [i for i, g in enumerate(glyphs)
                   if isinstance(g, dict) and str(g.get("visibility", "")).lower() == "partial"]
        if partial:
            out.append({"field": "glyphs[].visibility", "reason": f"{len(partial)} 个牌点可见性为 partial"})
    for item in invalid_ranks:
        out.append({"field": f"glyphs[{item['index']}].rank", "reason": item["reason"]})
    return out


def _classify_uncertainties(uncertainties: Sequence[dict]) -> dict:
    """区分点数真值不确定、只有框/定位不确定、以及影响范围未知。"""
    rank_blockers: list[dict] = []
    box_blockers: list[dict] = []
    unknown_blockers: list[dict] = []
    rank_tokens = ("rank", "label", "牌点", "点数", "点值", "错点")
    box_tokens = ("center_precision", "bbox", "box", "框", "locat", "定位")
    rank_error_tokens = ("错点", "点数错误", "牌点错误", "label_wrong", "rank_wrong")
    for item in uncertainties:
        field_text = str(item.get("field") or "").lower()
        reason_text = str(item.get("reason") or "").lower()
        combined = field_text + " " + reason_text
        if any(token in field_text for token in ("center_precision", "bbox", "box", "locat")) or "中心" in field_text:
            box_blockers.append(dict(item))
        elif field_text == "notes":
            if any(token in combined for token in box_tokens) and not any(token in combined for token in rank_error_tokens):
                box_blockers.append(dict(item))
            else:
                unknown_blockers.append(dict(item))
        elif "visibility" in field_text or any(token in combined for token in rank_tokens):
            rank_blockers.append(dict(item))
        else:
            unknown_blockers.append(dict(item))
    return {
        "rank_multiset_blockers": rank_blockers,
        "localization_blockers": box_blockers,
        "unknown_scope_blockers": unknown_blockers,
        "blocks_rank_multiset": bool(rank_blockers or unknown_blockers),
        "blocks_localization": bool(rank_blockers or box_blockers or unknown_blockers),
    }


def _coverage_for(annotation: dict) -> dict:
    regions = annotation.get("regions")
    declared = sorted(regions.keys()) if isinstance(regions, dict) else []
    explicit = annotation.get("coverage") if isinstance(annotation.get("coverage"), dict) else {}
    full = explicit.get("full_image") is True or "full_image" in declared
    return {
        "declared_regions": declared,
        "evaluation_region": "regions.hand",
        "full_image": bool(full),
        "scope": "full_image" if full else "partial_region",
        "note": "整图覆盖" if full else "仅声明局部区域；局部覆盖不等于整图覆盖",
    }


# ---------- 清单 / 资格 / 协议 ----------

def build_manifest(project_root: Path, image_paths: Sequence[Path]) -> dict:
    ann_dir = project_root / "dataset" / "annotations"
    by_hash: dict[str, list[str]] = {}
    images = []
    input_errors = []
    for p in sorted((Path(x) for x in image_paths), key=lambda x: x.name):
        errors: list[str] = []
        exists = p.exists()
        sha = None
        dims = None
        if not exists:
            errors.append("输入图片文件不存在")
        else:
            try:
                sha = _sha256(p)
            except Exception as exc:
                errors.append(f"读取图片哈希失败：{type(exc).__name__}: {exc}")
            dims = _read_dims(p)
            if dims is None:
                errors.append("图片无法解码或尺寸无效")
        if sha:
            by_hash.setdefault(sha, []).append(p.name)

        expected_ann = ann_dir / (p.stem + ".json")
        annotation_present = expected_ann.exists()
        ann = None
        annotation_error = None
        annotation_file_sha = None
        if annotation_present:
            try:
                annotation_file_sha = _sha256(expected_ann)
                ann = _load_annotation(expected_ann)
                if not isinstance(ann, dict):
                    annotation_error = "标注根节点不是 JSON 对象"
                    ann = None
            except Exception as exc:
                annotation_error = f"标注读取/解析失败：{type(exc).__name__}: {exc}"
                ann = None
        else:
            annotation_error = "标注文件缺失"

        ann = ann or {}
        parse_ok = bool(annotation_present and annotation_error is None)
        glyphs = ann.get("glyphs")
        raw_ranks = []
        if isinstance(glyphs, list):
            raw_ranks = [g.get("rank") if isinstance(g, dict) else g for g in glyphs]
        normalized, invalid_ranks = normalize_rank_entries(raw_ranks)
        regions = ann.get("regions") if isinstance(ann.get("regions"), dict) else None
        coverage = _coverage_for(ann) if parse_ok else {
            "declared_regions": [], "evaluation_region": "regions.hand",
            "full_image": False, "scope": "no_annotation",
            "note": "无可用标注",
        }
        human = _find_human_confirmation(ann, coverage["declared_regions"], ["hand"]) if parse_ok else {
            "found": False, "status": "未找到人工确认依据", "reason": "无可用标注",
            "records": [], "rejected_records": [], "full_image_confirmed": False,
            "confirmed_regions": [], "target_evaluation_regions": ["hand"],
            "scope_unresolved": False, "unresolved_scope_records": [],
            "searched_fields": [], "filename_inference_used": False,
        }
        machine = _find_machine_evidence(ann) if parse_ok else {
            "recorded": False, "status": "无可用标注", "evidence": [],
        }
        disputes = _find_unresolved_disputes(ann) if parse_ok else []
        uncertainties = _find_uncertainties(ann, invalid_ranks) if parse_ok else []
        uncertainty_assessment = _classify_uncertainties(uncertainties)
        has_per_card_boxes = any(
            isinstance(g, dict) and (
                _safe_int(g.get("center_x")) is not None
                or _safe_int(g.get("center_y")) is not None
                or (isinstance(g.get("bbox"), (list, tuple)) and len(g["bbox"]) == 4)
                or (isinstance(g.get("glyph_bbox"), (list, tuple)) and len(g["glyph_bbox"]) == 4)
            )
            for g in (glyphs or [])
        )

        declared_sha = ann.get("sha256")
        declared_w, declared_h = ann.get("width"), ann.get("height")
        actual_w = dims[0] if dims else None
        actual_h = dims[1] if dims else None
        hash_match = bool(
            is_hash_consistent(declared_sha, sha)
            and is_valid_sha256(declared_sha) and is_valid_sha256(sha)
        ) if parse_ok else False
        dim_match = is_dimension_consistent(declared_w, declared_h, actual_w, actual_h) if parse_ok else False
        hash_reason = _hash_reason(declared_sha, sha) if parse_ok else "无可用标注"
        dim_reason = _dimension_reason(declared_w, declared_h, actual_w, actual_h) if parse_ok else "无可用标注"

        record_ids = {
            "screenshot_id": ann.get("screenshot_id"),
            "holding_id": ann.get("holding_id"),
            "group_id": ann.get("group_id"),
            "entity_ids": [
                g.get("entity_id") for g in glyphs or []
                if isinstance(g, dict) and g.get("entity_id")
            ],
        }
        evidence = {
            "annotation": {
                "path": str(expected_ann),
                "relative_path": expected_ann.relative_to(project_root).as_posix(),
                "file_sha256": annotation_file_sha,
                "present": annotation_present,
                "parse_ok": parse_ok,
                "error": annotation_error,
                "fields_used": [
                    "sha256", "width", "height", "glyphs[].rank", "glyphs[].visibility",
                    "glyphs[].center_precision", "regions", "coverage", "human_confirmation",
                    "unresolved_disputes", "notes",
                ],
                "record_ids": record_ids,
            },
            "hash": {
                "declared_image_sha256": declared_sha,
                "actual_image_sha256": sha,
                "match": hash_match,
                "reason": hash_reason,
            },
            "dimensions": {
                "declared": [declared_w, declared_h],
                "actual": [actual_w, actual_h],
                "match": dim_match,
                "reason": dim_reason,
            },
            "human_confirmation": human,
            "machine_annotation": machine,
            "coverage": coverage,
            "unresolved_disputes": disputes,
            "unresolved_dispute_status": "存在未解决争议" if disputes else "未发现明确未解决争议",
            "uncertainties": uncertainties,
            "uncertainty_assessment": uncertainty_assessment,
            "invalid_ranks": invalid_ranks,
            "unknowns": [
                x for x in [
                    None if annotation_present else "标注文件存在性/内容未知",
                    None if human["found"] else "人工确认依据未找到",
                    None if not human.get("scope_unresolved") else "人工确认作用域缺失或无法识别",
                    None if machine["recorded"] else "标注来源未明确声明为机器或人工",
                ] if x
            ],
        }

        images.append({
            "filename": p.name,
            "path": str(p),
            "exists": exists,
            "sha256": sha,
            "width": actual_w,
            "height": actual_h,
            "decodable": dims is not None,
            "format": p.suffix.lower(),
            "input_errors": errors,
            "annotation_present": annotation_present,
            "annotation_parse_ok": parse_ok,
            "annotation_error": annotation_error,
            "annotation_path": str(expected_ann) if annotation_present else None,
            "expected_annotation_path": str(expected_ann),
            "annotation_relative_path": expected_ann.relative_to(project_root).as_posix(),
            "annotation_file_sha256": annotation_file_sha,
            "annotation_version": ann.get("annotation_version"),
            "annotation_sha256": declared_sha,
            "annotation_width": declared_w,
            "annotation_height": declared_h,
            "hash_match": hash_match,
            "hash_reason": hash_reason,
            "dimension_match": dim_match,
            "dimension_reason": dim_reason,
            "game_id": ann.get("game_id"),
            "holding_id": ann.get("holding_id"),
            "screenshot_id": ann.get("screenshot_id"),
            "group_id": ann.get("group_id"),
            "hand_rank_list": raw_ranks,
            "hand_ranks_raw": raw_ranks,
            "hand_ranks_normalized": normalized,
            "invalid_ranks": invalid_ranks,
            "has_per_card_boxes": has_per_card_boxes,
            "regions": regions,
            "coverage": coverage,
            "human_confirmation": human,
            "machine_annotation": machine,
            "unresolved_disputes": disputes,
            "uncertainties": uncertainties,
            "uncertainty_assessment": uncertainty_assessment,
            "evidence": evidence,
        })
        for err in errors:
            input_errors.append({"filename": p.name, "error": err})
        if annotation_error:
            input_errors.append({"filename": p.name, "error": annotation_error})

    for im in images:
        if im["sha256"]:
            dup = [n for n in by_hash[im["sha256"]] if n != im["filename"]]
            im["duplicate_of"] = dup if dup else None
        else:
            im["duplicate_of"] = None
    return {
        "generated_at": datetime.now().astimezone().isoformat(),
        "images": images,
        "same_hash_groups": {h: v for h, v in by_hash.items() if len(v) > 1},
        "input_errors": input_errors,
    }


def build_eligibility(manifest: dict) -> list[dict]:
    out = []
    for im in manifest["images"]:
        ev = im.get("evidence") or {}
        human = ev.get("human_confirmation") or {}
        coverage = ev.get("coverage") or im.get("coverage") or {}
        uncertainty = ev.get("uncertainty_assessment") or im.get("uncertainty_assessment") or {}
        meta = {
            "annotation_present": im.get("annotation_present", False),
            "annotation_parse_ok": im.get("annotation_parse_ok", False),
            "sha256_consistent": im.get("hash_match"),
            "dimension_consistent": im.get("dimension_match"),
            "has_human_confirmation": bool(human.get("found")),
            "has_full_human_confirmation": bool(human.get("full_image_confirmed")),
            "confirmed_regions": human.get("confirmed_regions") or [],
            "evaluation_regions": ["hand"],
            "has_rank_list": bool(im.get("hand_ranks_raw")),
            "has_full_coverage": bool(coverage.get("full_image")),
            "has_per_card_boxes": bool(im.get("has_per_card_boxes", False)),
            "has_review_or_uncertain": bool(uncertainty.get("blocks_rank_multiset")),
            "rank_truth_uncertain": bool(uncertainty.get("rank_multiset_blockers")),
            "box_truth_uncertain": bool(uncertainty.get("localization_blockers")),
            "unknown_uncertainty": bool(uncertainty.get("unknown_scope_blockers")),
            "unresolved_disputes": im.get("unresolved_disputes") or [],
            "invalid_ranks": im.get("invalid_ranks") or [],
            "coverage": coverage,
            "human_confirmation_status": human.get("status"),
        }
        e = assess_eligibility(meta)
        e.update({
            "filename": im["filename"],
            "game_id": im.get("game_id"),
            "holding_id": im.get("holding_id"),
            "screenshot_id": im.get("screenshot_id"),
            "hand_rank_list": im.get("hand_ranks_raw"),
            "hand_ranks_normalized": im.get("hand_ranks_normalized"),
            "invalid_ranks": im.get("invalid_ranks") or [],
            "annotation_source": im.get("annotation_relative_path"),
            "annotation_file_sha256": im.get("annotation_file_sha256"),
            "annotation_evidence": ev,
            "human_confirmation": human,
            "human_confirmation_status": human.get("status", "未找到人工确认依据"),
            "machine_annotation": ev.get("machine_annotation"),
            "coverage": coverage,
            "unresolved_disputes": im.get("unresolved_disputes") or [],
            "unresolved_dispute_status": ev.get("unresolved_dispute_status", "未知"),
            "unknowns": ev.get("unknowns", []),
            "evaluation_regions": ["hand"],
            "uncertainty_assessment": ev.get("uncertainty_assessment") or {},
            "rejected_human_confirmations": human.get("rejected_records", []),
        })
        out.append(e)
    return out


def _pipeline_info(project_root: Path, protected: Optional[dict] = None) -> dict:
    config = {}
    try:
        config = json.loads((project_root / "config.json").read_text(encoding="utf-8"))
    except Exception:
        pass
    conf = config.get("confidence") if isinstance(config.get("confidence"), dict) else {}
    files = (protected or {}).get("files", {})
    return {
        "entry": "RecognitionPipeline().recognize(image_path)",
        "module": "vision.recognition_pipeline.RecognitionPipeline",
        "auto_confirm": conf.get("auto_confirm", 0.90),
        "review": conf.get("review", 0.70),
        "parameters_source": "config.json（若读取失败则记录说明书默认值 0.90/0.70）",
        "modified_this_round": False,
        "recognition_source_sha256": {
            k: v for k, v in files.items()
            if k.startswith("vision/") and k.endswith(".py")
        },
    }


def build_protocol(
    manifest: dict,
    eligibility: list[dict],
    pipeline_info: dict,
    protected_integrity: Optional[dict] = None,
    exclusion_rules: Optional[Sequence[str]] = None,
    invocation: Optional[dict] = None,
) -> dict:
    protected_integrity = protected_integrity or {"files": {}, "count": 0}
    files = protected_integrity.get("files", {})

    def pick(pred):
        return {k: v for k, v in files.items() if pred(k)}

    def hash_or_none(path: Path):
        try:
            return _sha256(path)
        except Exception:
            return None

    return {
        "protocol_version": "real-baseline-evaluation-v1",
        "frozen_at": datetime.now().astimezone().isoformat(),
        "entrypoint": {
            "module": "tools.evaluate_real_baseline",
            "official_command": OFFICIAL_COMMAND,
            "working_directory": "工程根目录（包含 vision/ 与 tools/）",
            "exit_code_recording": "由实际启动评估进程的外部调用方记录；本工具不写死 exit_code",
        },
        "pipeline": pipeline_info,
        "input": {
            "images": [{
                "filename": im["filename"],
                "path": im["path"],
                "sha256": im.get("sha256"),
                "width": im.get("width"),
                "height": im.get("height"),
                "decodable": im.get("decodable"),
                "annotation_file": im.get("annotation_relative_path"),
                "annotation_file_sha256": im.get("annotation_file_sha256"),
                "annotation_present": im.get("annotation_present"),
                "annotation_parse_ok": im.get("annotation_parse_ok"),
            } for im in manifest["images"]],
            "count": len(manifest["images"]),
            "input_errors": manifest.get("input_errors", []),
        },
        "eligibility_basis": {
            "per_image": [{
                "filename": e["filename"],
                "level": e["level"],
                "reasons": e.get("reasons", []),
                "human_confirmation_status": e.get("human_confirmation_status"),
                "unresolved_dispute_status": e.get("unresolved_dispute_status"),
                "coverage": e.get("coverage"),
                "annotation_file_sha256": e.get("annotation_file_sha256"),
            } for e in eligibility],
            "rules": {
                "hash": "标注 sha256 与输入图片实际 SHA-256 均须为合法 64 位十六进制且一致",
                "dimensions": "标注 width/height 与解码尺寸均须为正整数且一致",
                "human_confirmation": "仅接受标注中显式确认动作 + 确认人的记录；文件名不构成证据",
                "coverage": "局部区域只可支持局部评分，不得当作整图覆盖",
                "disputes": "存在未解决争议时不得成为该范围正式真值",
                "invalid_ranks": "无法标准化牌点保留原始值并拒绝正式评分",
            },
        },
        "roi_rule": {
            "source": "标注 regions.hand",
            "truth_label": "标注提供的局部区域，不是人工真值 ROI",
            "coordinate_transform": {
                "prediction_space": "crop",
                "crop_origin_in_source": "region [x, y, w, h] 的 x/y",
                "source_bbox_from_crop_bbox": "source_x = px + x; source_y = py + y; source_w = pw; source_h = ph",
                "note": "ROI 预测框使用裁剪坐标，不反写回整图预测",
            },
        },
        "matching_rule": "多重集匹配（点数张数），不比较逐牌位置；无可靠逐牌框，不计算定位指标",
        "metric_denominators": "零分母写 null，不默认 100%；未运行/失败/无对照依据的指标为 null",
        "formal_scoring": {
            "data_eligible": has_formal_truth(eligibility),
            "data_eligible_partial": has_formal_region_truth(eligibility),
            "tool_capability": "not_implemented",
            "note": "本轮不实现正式评分；资格与能力分别记录",
        },
        "sample_status": "本批样本此前已用于开发与检查，属既有样本诊断，非独立测试集",
        "non_finite_json_convention": "NaN/Inf 以字符串 NaN/Infinity/-Infinity 表示",
        "hashes": {
            "config_sha256": files.get("config.json"),
            "evaluation_script_sha256": files.get("tools/evaluate_real_baseline.py")
            or hash_or_none(Path(__file__).resolve()),
            "evaluation_test_sha256": files.get("tests/test_real_baseline_evaluator.py")
            or hash_or_none(Path(__file__).resolve().parents[1] / "tests" / "test_real_baseline_evaluator.py"),
            "recognition_dependency_hashes": pick(lambda k: k.startswith(("vision/", "models/", "tracking/", "state/", "capture/", "api/", "app/", "display/", "external/", "storage/"))),
            "template_hashes": pick(lambda k: k.startswith("dataset/templates/")),
            "model_hashes": pick(lambda k: k.startswith("models_weights/")),
            "test_hashes": pick(lambda k: k.startswith("tests/")),
            "historical_report_hashes": pick(lambda k: k.startswith("output/")),
        },
        "protected_integrity_baseline": protected_integrity,
        "exclusion_rules": list(exclusion_rules or []),
        "invocation": invocation or {},
    }


# ---------- 推理 ----------

def _default_recognize(path: str):
    from vision.recognition_pipeline import RecognitionPipeline
    return RecognitionPipeline().recognize(path)


def _fmt_conf(v) -> str:
    if isinstance(v, (int, float)) and math.isfinite(v):
        return f"{v:.2f}"
    return str(v)


def _write_overlay(image_path: Path, result_dict: dict, out_path: Path) -> Path:
    from vision.image_io import read_image, write_image
    img = read_image(image_path, cv2.IMREAD_COLOR)
    for r in result_dict.get("results", []):
        bbox = r.get("bbox")
        if not bbox or len(bbox) != 4:
            continue
        x, y, w, h = (int(v) for v in bbox)
        color = _STATUS_COLORS.get(r.get("status"), (128, 128, 128))
        cv2.rectangle(img, (x, y), (x + w, y + h), color, 2)
        label = f"{r.get('rank')} {_fmt_conf(r.get('confidence'))} {r.get('status')}"
        cv2.putText(img, label, (x, max(15, y - 5)), cv2.FONT_HERSHEY_SIMPLEX, 0.5, color, 1, cv2.LINE_AA)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    write_image(out_path, img)
    return out_path


def _run_full(manifest: dict, recognize_fn, overlays_dir: Path) -> list:
    runs = []
    for im in manifest["images"]:
        p = Path(im["path"])
        if not im.get("exists"):
            rec = {"image_path": str(p), "ok": False, "ran": False,
                   "exception": "输入图片文件不存在", "elapsed_seconds": None, "result": None}
        elif not im.get("decodable"):
            rec = {"image_path": str(p), "ok": False, "ran": False,
                   "exception": "输入图片无法解码", "elapsed_seconds": None, "result": None}
        else:
            rec = run_one(p, recognize_fn)
        if rec["ok"]:
            try:
                _write_overlay(p, rec["result"], overlays_dir / f"{p.stem}_full.png")
            except Exception as exc:
                rec["overlay_error"] = f"{type(exc).__name__}: {exc}"
        runs.append(rec)
    return runs


def _validate_region(region) -> tuple[Optional[list[int]], Optional[str]]:
    if not isinstance(region, (list, tuple)):
        return None, "ROI 缺失或不是四元列表"
    if len(region) != 4:
        return None, f"ROI 位数非法：期望 4，实际 {len(region)}"
    vals = []
    for value in region:
        v = _safe_int(value)
        if v is None:
            return None, f"ROI 含非法坐标值：{value!r}"
        vals.append(v)
    x, y, w, h = vals
    if w <= 0 or h <= 0:
        return None, f"ROI 宽高必须为正数：w={w}, h={h}"
    if x < 0 or y < 0:
        return None, f"ROI 原点不能为负数：x={x}, y={y}"
    return vals, None


def _crop_region(image_path: Path, region: Sequence[int], out_path: Path) -> tuple[Optional[Path], Optional[str]]:
    from vision.image_io import read_image, write_image
    try:
        img = read_image(image_path, cv2.IMREAD_COLOR)
    except Exception as exc:
        return None, f"ROI 裁剪读图失败：{type(exc).__name__}: {exc}"
    if img is None:
        return None, "ROI 裁剪读图失败：图片无法解码"
    x, y, w, h = (int(v) for v in region)
    H, W = img.shape[:2]
    if x + w > W or y + h > H:
        return None, f"ROI 越界：region=({x},{y},{w},{h}), image=({W}x{H})"
    crop = img[y:y + h, x:x + w]
    if crop.size == 0:
        return None, "ROI 裁剪结果为空"
    try:
        out_path.parent.mkdir(parents=True, exist_ok=True)
        write_image(out_path, crop)
    except Exception as exc:
        return None, f"ROI 裁剪写图失败：{type(exc).__name__}: {exc}"
    return out_path, None


def _run_roi(manifest: dict, recognize_fn, out_dir: Path) -> list:
    entries = []
    for im in manifest["images"]:
        name = im["filename"]
        entry = {
            "filename": name,
            "image": name,
            "game_id": im.get("game_id"),
            "holding_id": im.get("holding_id"),
            "annotation_source": im.get("annotation_relative_path"),
            "region_name": "hand",
            "region": None,
            "region_raw": (im.get("regions") or {}).get("hand") if isinstance(im.get("regions"), dict) else None,
            "status": "not_run",
            "reason": None,
            "crop_path": None,
            "source_offset": None,
            "coordinate_transform": None,
            "run": None,
        }
        if not im.get("annotation_present"):
            entry["status"] = "missing_annotation"
            entry["reason"] = im.get("annotation_error") or "标注文件缺失"
            entries.append(entry)
            continue
        if not im.get("annotation_parse_ok"):
            entry["status"] = "annotation_error"
            entry["reason"] = im.get("annotation_error") or "标注无法解析"
            entries.append(entry)
            continue
        regions = im.get("regions")
        hand = regions.get("hand") if isinstance(regions, dict) else None
        if hand is None:
            entry["status"] = "missing_roi"
            entry["reason"] = "标注未提供 regions.hand"
            entries.append(entry)
            continue
        box, err = _validate_region(hand)
        if err:
            entry["status"] = "invalid_roi"
            entry["reason"] = err
            entries.append(entry)
            continue
        x, y, w, h = box
        crop_path = out_dir / "roi_crops" / f"{Path(name).stem}_hand.png"
        crop, crop_err = _crop_region(Path(im["path"]), box, crop_path)
        if crop_err or crop is None:
            entry["status"] = "invalid_roi"
            entry["reason"] = crop_err
            entries.append(entry)
            continue
        entry["region"] = {
            "source": "regions.hand",
            "box": box,
            "crop_path": str(crop),
            "source_image_size": [im.get("width"), im.get("height")],
        }
        entry["source_offset"] = [x, y]
        entry["coordinate_transform"] = {
            "prediction_space": "crop",
            "crop_origin_in_source": [x, y],
            "source_bbox_from_crop_bbox": f"source_x = px + {x}; source_y = py + {y}; source_w = pw; source_h = ph",
            "note": "预测框坐标属于裁剪图，需按该偏移换算回原图；未用裁剪框冒充整图框",
        }
        r = run_one(crop, recognize_fn)
        entry["run"] = {k: v for k, v in r.items() if k != "_raw"}
        if r["ok"]:
            entry["status"] = "inference_ok"
            try:
                _write_overlay(crop, r["result"], out_dir / "overlays" / f"{Path(name).stem}_hand_roi.png")
            except Exception as exc:
                entry["overlay_error"] = f"{type(exc).__name__}: {exc}"
        else:
            entry["status"] = "inference_failed"
            entry["reason"] = r.get("exception") or "ROI 推理失败"
        entries.append(entry)
    return entries


# ---------- 指标 / 错误目录 / 待复核 ----------

def _pred_multisets(result: dict) -> dict:
    all_ranks = [r["rank"] for r in result.get("results", []) if r.get("rank")]
    confirmed_ranks = [r["rank"] for r in result.get("results", [])
                       if r.get("status") == "CONFIRMED" and r.get("rank")]
    return {
        "all": multiset_counts(all_ranks),
        "confirmed": multiset_counts(confirmed_ranks),
    }


def build_metrics(manifest: dict, roi_runs: list) -> tuple[dict, dict]:
    """ROI 诊断：仅纳入哈希/尺寸一致且标注可用的机器标注对照。"""
    per_image = []
    by_name = {im["filename"]: im for im in manifest["images"]}
    roi_by_name = {}
    for entry in roi_runs:
        name = entry.get("filename") or entry.get("image")
        if name:
            roi_by_name[name] = entry

    for name, im in by_name.items():
        entry = roi_by_name.get(name) or {
            "filename": name, "status": "not_run", "run": None, "reason": "无 ROI 诊断记录",
            "coordinate_transform": None,
        }
        raw_truth = im.get("hand_ranks_raw") or []
        normalized = im.get("hand_ranks_normalized")
        if normalized is None:
            normalized, norm_invalid = normalize_rank_entries(raw_truth)
            invalid = list(im.get("invalid_ranks") or []) + norm_invalid
        else:
            invalid = list(im.get("invalid_ranks") or [])
        truth_counts = multiset_counts(normalized) if raw_truth else {}
        run = entry.get("run")
        run_ok = bool(entry.get("status") == "inference_ok" and run and run.get("ok"))
        preds = _pred_multisets(run["result"]) if run_ok else None
        status_counts = count_results_by_status(run["result"]) if run_ok else None
        boxes_dropped = run["result"].get("boxes_dropped", 0) if run_ok else None

        exclusion_reasons: list[str] = []
        if not im.get("annotation_present"):
            exclusion_reasons.append(im.get("annotation_error") or "标注文件缺失")
        elif not im.get("annotation_parse_ok"):
            exclusion_reasons.append(im.get("annotation_error") or "标注无法解析")
        if im.get("hash_match") is not True:
            exclusion_reasons.append(im.get("hash_reason") or "无法核验标注/图片哈希一致性")
        if im.get("dimension_match") is not True:
            exclusion_reasons.append(im.get("dimension_reason") or "无法核验标注/图片尺寸一致性")
        if im.get("annotation_present") and im.get("annotation_parse_ok") and not raw_truth:
            exclusion_reasons.append("无可用标注点数列表")
        if invalid:
            exclusion_reasons.append("标注点数含无法标准化值，拒绝继续评分：" + "；".join(
                f"{x.get('raw')!r}: {x.get('reason')}" for x in invalid
            ))

        base = {
            "filename": name,
            "region": "regions.hand",
            "holding_id": im.get("holding_id"),
            "annotation_source": im.get("annotation_relative_path"),
            "reference_label": "机器/非人工标注候选对照；非正式准确率",
            "truth_counts": truth_counts,
            "annotation_truth_raw": raw_truth,
            "truth_invalid_ranks": invalid,
            "hash_match": im.get("hash_match"),
            "dimension_match": im.get("dimension_match"),
            "run_status": entry.get("status"),
            "coordinate_transform": entry.get("coordinate_transform"),
            "pred_all": preds["all"] if preds else None,
            "pred_confirmed": preds["confirmed"] if preds else None,
            "status_counts": status_counts,
            "boxes_dropped": boxes_dropped,
            "zero_candidates": (
                len(run["result"].get("results", [])) == 0 if run_ok else None
            ),
            "all_failed": (
                bool(run["result"].get("results"))
                and status_counts["FAILED"] == len(run["result"].get("results", []))
                if run_ok else None
            ),
        }
        if exclusion_reasons:
            base.update({
                "metrics": {"all": None, "confirmed": None},
                "metrics_reason": "；".join(exclusion_reasons),
                "excluded_from_diagnostic": True,
            })
            per_image.append(base)
            continue
        if not run_ok:
            reason = entry.get("reason") or (run or {}).get("exception") or "ROI 未运行或推理失败"
            base.update({
                "metrics": {"all": None, "confirmed": None},
                "metrics_reason": reason,
                "excluded_from_diagnostic": True,
            })
            per_image.append(base)
            continue
        base.update({
            "metrics": {
                "all": compute_multiset_metrics(truth_counts, preds["all"]),
                "confirmed": compute_multiset_metrics(truth_counts, preds["confirmed"]),
            },
            "metrics_reason": None,
            "excluded_from_diagnostic": False,
        })
        per_image.append(base)

    def agg(key):
        tp = fp = fn = 0
        n = 0
        excluded = []
        for pi in per_image:
            m = pi.get("metrics", {}).get(key)
            if m is not None:
                tp += m["tp"]; fp += m["fp"]; fn += m["fn"]; n += 1
            else:
                excluded.append({"filename": pi["filename"], "reason": pi.get("metrics_reason")})
        if n == 0:
            return {
                "tp": None, "fp": None, "fn": None,
                "precision": None, "recall": None, "f1": None,
                "scored_images": 0, "excluded_images": excluded,
            }
        return {
            "tp": tp, "fp": fp, "fn": fn,
            "precision": tp / (tp + fp) if (tp + fp) > 0 else None,
            "recall": tp / (tp + fn) if (tp + fn) > 0 else None,
            "f1": (2 * tp) / (2 * tp + fp + fn) if (2 * tp + fp + fn) > 0 else None,
            "scored_images": n, "excluded_images": excluded,
        }

    excluded_map: dict[str, str] = {}
    for pi in per_image:
        if pi.get("metrics", {}).get("all") is None:
            excluded_map[pi["filename"]] = pi.get("metrics_reason") or "无可用对照数据"
    summary = {
        "kind": "machine_reference_diagnostic_roi",
        "label": "机器/非人工标注候选对照（手牌 ROI 诊断），非正式准确率",
        "metrics_all_results": agg("all"),
        "metrics_confirmed_only": agg("confirmed"),
        "excluded_images": [
            {"filename": name, "reason": reason}
            for name, reason in sorted(excluded_map.items())
        ],
        "scope": "仅纳入图片哈希和尺寸一致、标注可解析且有可用点数列表的图片；不证明定位或分类准确率",
    }
    return per_image, summary


def build_error_catalog(manifest: dict, full_runs: list, roi_runs: list) -> list:
    out = []
    by_name = {im["filename"]: im for im in manifest["images"]}
    for rec in full_runs:
        name = Path(rec["image_path"]).name
        im = by_name.get(name, {})
        entry = {
            "filename": name,
            "region": "full_image",
            "game_id": im.get("game_id"),
            "holding_id": im.get("holding_id"),
            "run_ok": rec["ok"],
            "ran": rec.get("ran"),
            "exception": rec.get("exception"),
            "overlay_error": rec.get("overlay_error"),
            "finding_conclusion": "待核实",
            "uncertainty_note": "输出状态不等于人工确认的错误类型；无人工真值时不判断 UI 误检或点数错误",
        }
        if rec["ok"]:
            res = rec["result"]
            c = count_results_by_status(res)
            entry["status_counts"] = c
            entry["boxes_found"] = res.get("boxes_found")
            entry["boxes_dropped"] = res.get("boxes_dropped")
            entry["dropped_candidates"] = res.get("dropped_candidates", [])
            entry["confirmed_ranks"] = [r["rank"] for r in res.get("results", []) if r.get("status") == "CONFIRMED"]
            entry["review_ranks"] = [r["rank"] for r in res.get("results", []) if r.get("status") == "REVIEW"]
            entry["failed_ranks"] = [r["rank"] for r in res.get("results", []) if r.get("status") == "FAILED"]
            entry["no_spatial_matching_reason"] = "标注无可靠逐牌框/几何语义一致框，不计算逐牌错误率"
        out.append(entry)

    for roi in roi_runs:
        if roi.get("status") != "inference_ok":
            out.append({
                "filename": roi["filename"],
                "region": "hand",
                "game_id": roi.get("game_id"),
                "holding_id": roi.get("holding_id"),
                "run_status": roi.get("status"),
                "reason": roi.get("reason"),
                "run_ok": False,
                "finding_conclusion": "待核实",
            })
    return out


def build_manual_review(manifest: dict, eligibility: list[dict]) -> list[dict]:
    entries: dict[tuple[str, str], dict] = {}
    e_by_name = {e["filename"]: e for e in eligibility}

    def add(im, region, reason, what):
        key = (im["filename"], region)
        if key in entries:
            if reason and reason not in entries[key]["reason"]:
                entries[key]["reason"] += "；" + reason
            return
        entries[key] = {
            "filename": im["filename"],
            "region": region,
            "game_id": im.get("game_id"),
            "holding_id": im.get("holding_id"),
            "annotation_source": im.get("annotation_relative_path"),
            "annotation_file_sha256": im.get("annotation_file_sha256"),
            "reason": reason or "缺少可核验资格证据",
            "what_to_confirm": what,
            "finding_conclusion": "待核实",
        }

    for im in manifest["images"]:
        e = e_by_name.get(im["filename"], {})
        reasons = list(e.get("reasons") or [])
        if not e.get("eligible_for_whole_image_formal_score"):
            add(
                im, "full_image",
                "；".join(reasons) or "缺少整图正式评分资格证据",
                "核对标注来源/哈希/尺寸、整图覆盖、人工确认与争议状态；本轮不提供人工真值录入系统",
            )
        if not e.get("eligible_for_formal_score") or not e.get("eligible_for_whole_image_formal_score"):
            hand_reason = "手牌区域仅为局部标注，不能当作整图覆盖"
            if not im.get("annotation_present"):
                hand_reason = "标注文件缺失，无法核对 regions.hand"
            elif not im.get("annotation_parse_ok"):
                hand_reason = im.get("annotation_error") or "标注无法解析"
            elif not e.get("human_confirmation", {}).get("found"):
                hand_reason = "手牌区域标注未找到人工确认依据；局部覆盖不能当作整图覆盖"
            add(
                im, "hand", hand_reason,
                "核对 regions.hand 的点数、可见性、逐牌框和争议；确认结果是否覆盖该区域",
            )
    return [entries[k] for k in sorted(entries)]


def build_formal_metrics(eligibility: list[dict]) -> dict:
    whole = [e["filename"] for e in eligibility
             if e.get("eligible_for_whole_image_formal_score") or e.get("level") == "formal_truth"]
    partial = [e["filename"] for e in eligibility
               if (e.get("level") in ("formal_truth", "formal_partial")
                   or e.get("eligible_for_formal_score"))
               and not (e.get("eligible_for_whole_image_formal_score") or e.get("level") == "formal_truth")]
    return {
        "status": "not_implemented",
        "data_eligible": bool(whole),
        "data_eligible_images": whole,
        "data_eligible_partial_regions": partial,
        "data_eligibility_reason": (
            "存在整图正式评分资格样本" if whole else
            "当前数据不具备整图正式评分资格；仅可能具备局部区域资格" if partial else
            "当前数据不具备正式评分资格"
        ),
        "tool_capability": "not_implemented",
        "metrics": None,
        "reason": "正式评分算法与人工真值录入流程尚未实现；本轮不得输出无实际指标的 computed 状态",
        "future_work": "后续单独开发正式评分与人工真值录入，不在本轮范围内",
    }


# ---------- 源码 / 历史产物完整性 ----------

_EXCLUDED_DIR_NAMES = {"__pycache__", ".pytest_cache", ".git", ".audit_runtime"}
_PROTECTED_PREFIXES = (
    "dataset/", "models_weights/", "vision/", "tracking/", "state/", "models/",
    "capture/", "api/", "app/", "display/", "external/", "storage/",
    "game_profiles/", "tests/", "tools/", "output/",
)
_PROTECTED_EXACT = {"config.json", "requirements.txt", "main.py", "run.bat", "run.sh"}


def _is_protected_rel(rel: str) -> bool:
    rel = rel.replace("\\", "/")
    return rel in _PROTECTED_EXACT or any(rel.startswith(prefix) for prefix in _PROTECTED_PREFIXES)


def _rel_for_report(path: Path, root: Path) -> str:
    try:
        return path.resolve().relative_to(root.resolve()).as_posix()
    except Exception:
        return str(path.resolve())


def _source_integrity(project_root: Path, exclude_paths: Optional[Sequence[Path]] = None) -> dict:
    """非跟随链接地哈希受保护文件；排除本轮输出与缓存/临时目录。"""
    root = project_root.resolve()
    excluded = {Path(p).resolve() for p in (exclude_paths or [])}
    files: dict[str, str] = {}
    skipped_symlinks: list[str] = []
    errors: list[dict] = []

    def on_walk_error(exc):
        filename = getattr(exc, "filename", None)
        path = _rel_for_report(Path(filename), root) if filename else str(root)
        errors.append({
            "path": path,
            "error": f"{type(exc).__name__}: {exc}",
            "kind": "walk",
        })

    for dirpath, dirnames, filenames in os.walk(root, followlinks=False, onerror=on_walk_error):
        current = Path(dirpath)
        kept_dirs = []
        for name in sorted(dirnames):
            d = current / name
            if d.resolve() in excluded or name in _EXCLUDED_DIR_NAMES:
                continue
            if d.is_symlink():
                skipped_symlinks.append(_rel_for_report(d, root))
                continue
            kept_dirs.append(name)
        dirnames[:] = kept_dirs
        for name in sorted(filenames):
            p = current / name
            if p.is_symlink():
                skipped_symlinks.append(_rel_for_report(p, root))
                continue
            try:
                if p.resolve() in excluded:
                    continue
            except Exception:
                pass
            rel = _rel_for_report(p, root)
            if not _is_protected_rel(rel):
                continue
            try:
                files[rel] = _sha256(p)
            except Exception as exc:
                errors.append({"path": rel, "error": f"{type(exc).__name__}: {exc}"})
    exclusion_rules = [
        "排除本轮新运行目录及其全部内容",
        "排除 __pycache__、.pytest_cache、.git、.audit_runtime",
        "不跟随符号链接或目录联接",
        "历史 output 报告/运行产物纳入保护，不因本轮写入而排除",
    ]
    return {
        "root": str(root),
        "files": files,
        "count": len(files),
        "excluded_paths": [_rel_for_report(p, root) for p in sorted(excluded, key=str)],
        "exclusion_rules": exclusion_rules,
        "skipped_symlinks": sorted(set(skipped_symlinks)),
        "errors": errors,
    }


def _integrity_diff(before: dict, after: dict) -> dict:
    b = before.get("files", {})
    a = after.get("files", {})
    added = sorted(set(a) - set(b))
    removed = sorted(set(b) - set(a))
    modified = sorted(k for k in set(a) & set(b) if a[k] != b[k])
    return {
        "added": added,
        "removed": removed,
        "modified": modified,
        "changed": bool(added or removed or modified),
    }


def check_integrity(before: dict, after: dict) -> dict:
    """三态完整性：verified / changed / unverifiable；扫描错误绝不视为成功。"""
    diff = _integrity_diff(before, after)
    before_errors = list(before.get("errors") or [])
    after_errors = list(after.get("errors") or [])
    if before_errors or after_errors:
        status = "unverifiable"
    elif diff["changed"]:
        status = "changed"
    else:
        status = "verified"
    return {
        "status": status,
        "verified": status == "verified",
        "unchanged": status == "verified",
        "changes": diff,
        "before_errors": before_errors,
        "after_errors": after_errors,
        "before_error_count": len(before_errors),
        "after_error_count": len(after_errors),
        "error_paths": sorted({
            str(x.get("path")) for x in before_errors + after_errors if x.get("path")
        }),
    }


# ---------- 主流程 ----------

def _invocation_record(out: Path) -> dict:
    mode = "module_cli" if sys.argv and "evaluate_real_baseline" in Path(sys.argv[0]).name else "api_or_test"
    return {
        "argv": list(sys.argv),
        "cwd": str(Path.cwd()),
        "python_executable": sys.executable,
        "run_mode": mode,
        "output_dir": str(out),
        "official_command": OFFICIAL_COMMAND,
        "exit_code": None,
        "exit_code_recorded_by": "external caller",
        "note": "评估脚本不知道自身最终退出码，因此不写入固定 exit_code",
    }


def _dump(path: Path, data) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(sanitize_for_json(data), ensure_ascii=False, indent=2), encoding="utf-8")


def main(
    run_dir: str,
    project_root: Optional[Path] = None,
    images: Optional[Sequence[str]] = None,
    recognize_fn: Optional[Callable[[str], object]] = None,
) -> int:
    root = Path(project_root).resolve() if project_root else Path(__file__).resolve().parents[1]
    out = Path(run_dir).resolve()
    if out.exists():
        print(f"ERROR: output directory already exists: {out}", file=sys.stderr)
        return EXIT_OUTPUT_EXISTS

    if images is None:
        images = sorted(str(p) for p in (root / "dataset" / "raw").glob("*.jpg"))
    image_paths = [Path(i) for i in images]
    fn = recognize_fn or _default_recognize

    # 先完成只读输入检查；坏条目记录，不阻断其他有效截图。
    manifest = build_manifest(root, image_paths)
    eligibility = build_eligibility(manifest)
    source_before = _source_integrity(root, exclude_paths=[out])
    exclusion_rules = source_before["exclusion_rules"]

    try:
        out.mkdir(parents=True, exist_ok=False)
    except FileExistsError:
        print(f"ERROR: output directory already exists: {out}", file=sys.stderr)
        return EXIT_OUTPUT_EXISTS
    (out / "overlays").mkdir()
    (out / "roi_crops").mkdir()

    invocation = _invocation_record(out)
    pipeline_info = _pipeline_info(root, source_before)
    protocol = build_protocol(
        manifest, eligibility, pipeline_info, source_before, exclusion_rules, invocation,
    )
    # 协议与完整性基线必须在第一次推理调用前落盘。
    _dump(out / "evaluation_protocol.json", protocol)
    _dump(out / "image_manifest.json", manifest)
    _dump(out / "annotation_eligibility.json", eligibility)
    _dump(out / "source_integrity_before.json", source_before)
    _dump(out / "invocation.json", invocation)
    _dump(out / "evaluation_status.json", {
        "status": "running",
        "started_at": datetime.now().astimezone().isoformat(),
        "caller_must_record_exit_code": True,
    })

    full_runs = _run_full(manifest, fn, out / "overlays")
    roi_runs = _run_roi(manifest, fn, out)

    per_image_metrics, summary_metrics = build_metrics(manifest, roi_runs)
    error_catalog = build_error_catalog(manifest, full_runs, roi_runs)
    formal_metrics = build_formal_metrics(eligibility)
    manual_review = build_manual_review(manifest, eligibility)

    source_after = _source_integrity(root, exclude_paths=[out])
    integrity = check_integrity(source_before, source_after)
    source_after_report = dict(source_after)
    source_after_report["unchanged"] = integrity["unchanged"]
    source_after_report["integrity_status"] = integrity["status"]
    source_after_report["changes"] = integrity["changes"]
    source_after_report["integrity"] = integrity

    full_runs_clean = [{k: v for k, v in r.items() if k != "_raw"} for r in full_runs]
    predictions = {
        "pipeline": protocol["pipeline"],
        "full_image": full_runs_clean,
        "roi_diagnostic": roi_runs,
        "metric_kind": "machine_reference_diagnostic_roi_non_formal",
    }

    unknown_game_count = sum(1 for im in manifest["images"] if not im.get("game_id"))
    unknown_holding_count = sum(1 for im in manifest["images"] if not im.get("holding_id"))
    roi_status_counts = Counter(r.get("status") for r in roi_runs)
    levels = Counter(e.get("level") for e in eligibility)
    summary = {
        "formal": formal_metrics,
        "formal_data_eligibility": {
            "has_whole_image_formal_truth": has_formal_truth(eligibility),
            "has_any_formal_region_truth": has_formal_region_truth(eligibility),
            "levels": dict(levels),
        },
        "machine_reference_diagnostic": summary_metrics,
        "run_summary_full_image": summarize_results(full_runs_clean),
        "roi_status_counts": dict(roi_status_counts),
        "manual_review_count": len(manual_review),
        "unknown_game_count": unknown_game_count,
        "unknown_holding_count": unknown_holding_count,
        "integrity": {
            "status": integrity["status"],
            "verified": integrity["verified"],
            "unchanged": integrity["unchanged"],
            "changes": integrity["changes"],
            "before_errors": integrity["before_errors"],
            "after_errors": integrity["after_errors"],
            "before_error_count": integrity["before_error_count"],
            "after_error_count": integrity["after_error_count"],
            "error_paths": integrity["error_paths"],
        },
    }

    _dump(out / "predictions.json", predictions)
    _dump(out / "per_image_metrics.json", per_image_metrics)
    _dump(out / "summary_metrics.json", summary)
    _dump(out / "error_catalog.json", error_catalog)
    _dump(out / "manual_review_required.json", manual_review)
    _dump(out / "source_integrity_after.json", source_after_report)
    _dump(out / "environment.json", {
        "python_version": sys.version,
        "platform": platform.platform(),
        "opencv_version": cv2.__version__,
        "numpy_version": np.__version__,
    })
    _write_report(
        out, manifest, eligibility, protocol, full_runs_clean, roi_runs,
        per_image_metrics, summary_metrics, formal_metrics, manual_review, integrity,
    )
    status = {
        "verified": "completed",
        "changed": "integrity_changed",
        "unverifiable": "integrity_unverifiable",
    }.get(integrity["status"], "integrity_unverifiable")
    _dump(out / "evaluation_status.json", {
        "status": status,
        "finished_at": datetime.now().astimezone().isoformat(),
        "caller_must_record_exit_code": True,
        "integrity_status": integrity["status"],
        "integrity_unchanged": integrity["unchanged"],
        "integrity_before_error_count": integrity["before_error_count"],
        "integrity_after_error_count": integrity["after_error_count"],
    })
    return 0 if integrity["status"] == "verified" else EXIT_INTEGRITY_CHANGED


def _fmt_metric_line(m: dict) -> str:
    def f(v):
        return "null" if v is None else str(v)
    return f"TP={f(m.get('tp'))}, FP={f(m.get('fp'))}, FN={f(m.get('fn'))}, P={f(m.get('precision'))}, R={f(m.get('recall'))}, F1={f(m.get('f1'))}, scored_images={m.get('scored_images')}"


def _write_report(out, manifest, eligibility, protocol, full_runs, roi_runs, per_image, summary, formal, manual_review, integrity):
    full_summary = summarize_results(full_runs)
    n_images = len(manifest["images"])
    decodable = sum(1 for im in manifest["images"] if im.get("decodable"))
    dims = Counter(
        f"{im.get('width')}x{im.get('height')}"
        for im in manifest["images"] if im.get("decodable")
    )
    games = Counter(str(im.get("game_id")) for im in manifest["images"] if im.get("game_id"))
    unknown_game = sum(1 for im in manifest["images"] if not im.get("game_id"))
    unknown_holding = sum(1 for im in manifest["images"] if not im.get("holding_id"))
    levels = Counter(e.get("level") for e in eligibility)
    roi_status = Counter(r.get("status") for r in roi_runs)
    zero_candidate = sum(
        1 for r in full_runs
        if r.get("ok") and len(r.get("result", {}).get("results", [])) == 0
        and int(r.get("result", {}).get("boxes_dropped", 0) or 0) == 0
    )
    all_failed = sum(
        1 for r in full_runs
        if r.get("ok") and r.get("result", {}).get("results")
        and count_results_by_status(r["result"])["FAILED"] == len(r["result"].get("results", []))
    )
    lines = []
    lines.append("# 真实截图识别评估基线报告\n")
    lines.append(f"生成时间：{protocol['frozen_at']}\n")
    lines.append("## 0. 结论（先行）\n")
    lines.append(f"- 本次按实际输入处理 {n_images} 张截图；成功整图推理 {full_summary['ok']}/{full_summary['total']}。")
    lines.append(f"- 整图输出：CONFIRMED {full_summary['confirmed']}，REVIEW {full_summary['review']}，FAILED {full_summary['failed_status']}。")
    lines.append(f"- 正式评分数据资格：{'具备' if formal['data_eligible'] else '不具备'}；正式评分工具能力：{formal['tool_capability']}。")
    lines.append(f"- 待复核条目（按图片+区域去重）：{len(manual_review)}。")
    lines.append("- 下方 ROI 指标均明确标为机器/非人工标注候选对照，不是正式准确率。\n")
    lines.append("## 1. 数据清点\n")
    lines.append(f"- 截图总数：{n_images}")
    lines.append(f"- 可解码：{decodable}/{n_images}")
    lines.append(f"- 实际尺寸分布：{', '.join(f'{k}: {v}' for k, v in sorted(dims.items())) or '无'}")
    lines.append(f"- 已知牌局（game_id）：{len(games)} 个" + (f"；{', '.join(f'{k}: {v}' for k, v in sorted(games.items()))}" if games else ""))
    lines.append(f"- 未知牌局（game_id）：{unknown_game}")
    lines.append(f"- 未知持牌状态（holding_id）：{unknown_holding}")
    lines.append(f"- 标注文件存在：{sum(1 for im in manifest['images'] if im.get('annotation_present'))}/{n_images}；可解析：{sum(1 for im in manifest['images'] if im.get('annotation_parse_ok'))}/{n_images}")
    lines.append(f"- 重复哈希组：{len(manifest.get('same_hash_groups', {}))}\n")
    lines.append("## 2. 真值资格与正式评分\n")
    for level in sorted(levels):
        lines.append(f"- 资格级别 {level}：{levels[level]} 张")
    lines.append(f"- 整图正式真值：{sum(1 for e in eligibility if e.get('level') == 'formal_truth')} 张；局部正式资格：{sum(1 for e in eligibility if e.get('level') == 'formal_partial')} 张。")
    lines.append(f"- 正式评分数据资格：**{'具备' if formal['data_eligible'] else '不具备'}**。{formal['data_eligibility_reason']}")
    lines.append(f"- 正式评分工具能力：**{formal['tool_capability']}**。{formal['reason']}")
    lines.append("- 本工具不承诺“取得人工确认后即可复算正式准确率”；正式评分留待后续单独开发。\n")
    lines.append("## 3. 全样本整图运行状态\n")
    lines.append(f"- 运行成功 {full_summary['ok']}/{full_summary['total']}，失败 {full_summary['failed']}，未运行 {full_summary['not_run']}，空输出 {full_summary['empty_output']}")
    lines.append(f"- CONFIRMED {full_summary['confirmed']}，REVIEW {full_summary['review']}，FAILED {full_summary['failed_status']}，丢弃候选 {full_summary['dropped']}")
    lines.append(f"- 零候选截图：{zero_candidate}；全部结果均为 FAILED 的截图：{all_failed}")
    lines.append("- 上述计数来自本次实际输出；“全部 FAILED”不能表述为“分类准确率已证实为零”。\n")
    lines.append("## 4. 手牌 ROI 标注对照诊断（非正式准确率）\n")
    lines.append("- 区域来源：标注 regions.hand 裁剪；它是标注提供的局部区域，不是人工真值 ROI。")
    lines.append("- 预测框使用裁剪坐标；原图坐标 = 裁剪坐标 + source_offset，逐图偏移见 predictions.json.roi_diagnostic[].coordinate_transform。")
    for status, count in sorted(roi_status.items()):
        lines.append(f"- ROI 状态 {status}：{count}")
    m_all = summary["metrics_all_results"]
    m_conf = summary["metrics_confirmed_only"]
    lines.append(f"- 所有点数结果（机器/非人工对照）：{_fmt_metric_line(m_all)}")
    lines.append(f"- 仅 CONFIRMED（机器/非人工对照）：{_fmt_metric_line(m_conf)}")
    diagnostic_exclusions = summary.get("excluded_images", [])
    lines.append(f"- 诊断排除图片：{len(diagnostic_exclusions)}")
    for excluded in diagnostic_exclusions:
        lines.append(f"  - {excluded.get('filename')}：{excluded.get('reason')}")
    lines.append("- 多重集匹配只比较数量与点数，不证明逐牌位置正确；零分母与未运行/失败/无对照依据均写 null。\n")
    lines.append("## 5. 待人工复核清单\n")
    lines.append(f"- 唯一图片+区域条目数：{len(manual_review)}")
    lines.append("- 明细保留 holding_id、区域、原因和标注来源，见 manual_review_required.json。\n")
    lines.append("## 6. 完整性核验\n")
    integrity_status = integrity.get("status", "unverifiable")
    lines.append(f"- 完整性状态：**{integrity_status}**。")
    changes = integrity["changes"]
    lines.append(f"- 新增 {len(changes['added'])}，移除 {len(changes['removed'])}，修改 {len(changes['modified'])}。")
    if changes["modified"]:
        lines.append("- 修改文件：" + ", ".join(changes["modified"]))
    lines.append(f"- 扫描错误数量：before={integrity.get('before_error_count', 0)}，after={integrity.get('after_error_count', 0)}。")
    scan_errors = list(integrity.get("before_errors") or []) + list(integrity.get("after_errors") or [])
    for err in scan_errors:
        lines.append(f"- 扫描错误：{err.get('path')}: {err.get('error')}")
    if integrity_status == "verified":
        lines.append("- 前后扫描无错误，且文件集合与哈希完全一致。")
    elif integrity_status == "changed":
        lines.append("- 前后扫描无错误，但受保护文件发生新增、移除或哈希变化。")
    else:
        lines.append("- 至少一侧扫描存在受保护文件读取错误，完整性无法验证；不得改写为成功。")
    lines.append("- 保护范围覆盖原图、标注、生产源码、测试、模型、模板、配置和已有历史报告；本轮运行目录排除，且不跟随链接。\n")
    lines.append("## 7. 诊断边界\n")
    lines.append("- “UI 误检”“点数错误”等结论：**待核实**。当前没有人工确认真值，不能从候选状态反推具体错误类型。")
    lines.append("- 缺 ROI、非法 ROI、推理失败均保留记录与原因；未运行/失败/无对照依据的指标为 null，不算作成功评分。\n")
    lines.append("## 8. 正式入口与命令记录\n")
    lines.append("PowerShell 正式入口：")
    lines.append(OFFICIAL_COMMAND)
    lines.append("- 工作目录：工程根目录（包含 vision/ 与 tools/）。")
    lines.append("- 输出目录必须不存在；命令与退出码由实际启动评估的调用方记录，本工具不写死 exit_code。")
    if not integrity["unchanged"]:
        lines.append("- 本次完整性核验发现受保护文件变化，调用方应以非零退出码结束。\n")
    else:
        lines.append("")
    (out / "REAL_RECOGNITION_BASELINE_REPORT.md").write_text("\n".join(lines), encoding="utf-8")


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description="真实截图识别评估基线")
    ap.add_argument("run_dir", help="全新的输出运行目录（必须不存在）")
    ap.add_argument("--project-root", default=None, help="工程根目录（默认工具所在工程）")
    args = ap.parse_args()
    try:
        exit_code = main(args.run_dir, project_root=args.project_root)
    except Exception as exc:
        print(f"ERROR: {type(exc).__name__}: {exc}", file=sys.stderr)
        raise SystemExit(1)
    if exit_code == 0:
        print(f"evaluation_status=completed output_dir={Path(args.run_dir).resolve()}")
    else:
        print(f"evaluation_status=failed output_dir={Path(args.run_dir).resolve()} exit_code={exit_code}", file=sys.stderr)
    raise SystemExit(exit_code)
