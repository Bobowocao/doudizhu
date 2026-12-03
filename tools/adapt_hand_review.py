"""人工手牌复核结果与评估器实际 hand ROI 推理结果的只读多重集对照诊断。

输入：
- review JSON（prepare_hand_review 导出）
- validation_report.json（校验报告）
- 既有评估运行目录（含 predictions.json 等 6 个产物）
输出：hand rank_multiset 识别诊断报告（JSON + Markdown）。

约束（本工具只读，不会重新运行识别器）：
- 预测只来自 predictions.json 中 roi_diagnostic[].run.result.results[]。
- 不读取 machine_candidate.ranks、annotation glyphs[]、full_image 作为预测。
- 只纳入 validation 有效、review confirmed、scope/content=hand/rank_multiset、
  图片身份/哈希/尺寸/ROI box 全一致、ROI inference 成功的记录。
- 任何条件不满足的条目逐条排除，并给出稳定 reason_code 与可读说明。
- 输入文件只读，写输出前后核对全部输入 SHA-256；变化则非零退出。
- 这是非正式识别诊断，不是正式准确率；formal_metrics 恒为 null。
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import sys
import tempfile
from collections import Counter
from datetime import datetime
from pathlib import Path
from typing import Optional, Sequence

from PIL import Image

from tools.prepare_hand_review import (
    RANK_ORDER,
    SCHEMA_VERSION as REVIEW_SCHEMA_VERSION,
    VALIDATION_SCHEMA_VERSION,
    validate_rank_multiset,
)

DIAGNOSTIC_SCHEMA_VERSION = "hand-rank-multiset-diagnostic-v1"
REPORT_KIND = "hand_rank_multiset_recognition_diagnostic"
EVAL_STATUS_DIAGNOSTIC = "diagnostic_only"
EVAL_STATUS_NOT_EVALUABLE = "not_evaluable"
FORMAL_SCORING_NOT_IMPLEMENTED = "not_implemented"

OUTPUT_EXISTS_CODE = 2
INVALID_INPUT_CODE = 1

# 评估运行目录中必须读取的产物（读范围明确且可审计）。
EVALUATION_FILES = (
    "predictions.json",
    "image_manifest.json",
    "evaluation_protocol.json",
    "evaluation_status.json",
    "source_integrity_before.json",
    "source_integrity_after.json",
)

# 稳定 reason_code（机器可读）。顺序即“主因”优先级。
RC_REVIEW_MISSING = "review_file_missing"
RC_REPORT_MISSING = "validation_file_missing"
RC_REVIEW_SCHEMA = "review_schema_invalid"
RC_REPORT_SCHEMA = "validation_schema_invalid"
RC_REPORT_NOT_VALID = "validation_not_valid"
RC_REPORT_HASH_MISMATCH = "validation_hash_mismatch"
RC_VALIDATION_DUPLICATE_ID = "duplicate_validation_review_id"
RC_VALIDATION_DUPLICATE_FILENAME = "duplicate_validation_filename"
RC_VALIDATION_DUPLICATE_IMAGE = "duplicate_validation_image"
RC_VALIDATION_FILENAME_MISMATCH = "validation_filename_mismatch"
RC_VALIDATION_SUMMARY_MISMATCH = "validation_summary_mismatch"
RC_INTEGRITY_SCHEMA = "source_integrity_schema_invalid"
RC_INTEGRITY_ERRORS = "source_integrity_errors"
RC_INTEGRITY_ROOT = "source_integrity_root_mismatch"
RC_INTEGRITY_CHANGED = "source_integrity_changed"
RC_INTEGRITY_MISMATCH = "source_integrity_mismatch"
RC_EVAL_INTEGRITY_MISMATCH = "evaluation_integrity_mismatch"
RC_ROI_SCOPE_MISMATCH = "roi_scope_mismatch"
RC_EVAL_FILE_MISSING = "evaluation_file_missing"
RC_EVAL_NOT_COMPLETED = "evaluation_not_completed"
RC_EVAL_INTEGRITY_NOT_VERIFIED = "evaluation_integrity_not_verified"
RC_REVIEW_SCOPE_MISMATCH = "review_scope_mismatch"

RC_NOT_VALID_CONFIRMED = "not_valid_confirmed"
RC_DUPLICATE_REVIEW_ID = "duplicate_review_id"
RC_DUPLICATE_REVIEW_FILENAME = "duplicate_review_filename"
RC_REVIEW_ITEM_MISSING = "review_item_missing"
RC_REVIEW_NOT_CONFIRMED = "review_not_confirmed"
RC_SCOPE_CONTENT_MISMATCH = "scope_content_mismatch"
RC_HUMAN_RANK_INVALID = "human_rank_invalid"
RC_RANK_MISMATCH_WITH_VALIDATION = "rank_mismatch_with_validation"
RC_IMAGE_BINDING_MULTIPLE = "image_binding_multiple_valid_reviews"
RC_DUPLICATE_MANIFEST_FILENAME = "duplicate_manifest_filename"
RC_MANIFEST_BINDING_MISSING = "manifest_binding_missing"
RC_MANIFEST_IMAGE_MISMATCH = "manifest_image_mismatch"
RC_DUPLICATE_ROI_FILENAME = "duplicate_roi_filename"
RC_ROI_BINDING_MISSING = "roi_binding_missing"
RC_IMAGE_SHA_MISMATCH = "image_sha_mismatch"
RC_IMAGE_DIMENSION_MISMATCH = "image_dimension_mismatch"
RC_ROI_BOX_MISMATCH = "roi_box_mismatch"
RC_ROI_INFERENCE_FAILED = "roi_inference_failed"
RC_ROI_RESULT_STRUCTURE_INVALID = "roi_result_structure_invalid"
RC_PREDICTION_RANK_INVALID = "prediction_rank_invalid"

_RANK_SET = set(RANK_ORDER)

LIMITED_TO = (
    "本报告只对照 hand 区域 rank_multiset：人工确认点数 与 既有评估运行目录中"
    " ROI 推理实际输出的点数多重集。它不是逐牌定位、桌面出牌、整图识别或自动记牌"
    " 的评分，不是正式准确率、Precision、Recall 或 F1。"
)

BOUNDARY_DECLARATIONS = [
    "kind 为 hand_rank_multiset_recognition_diagnostic，仅诊断、非正式准确率。",
    "diagnostic_metrics 中的 TP/FP/FN、precision/recall/F1 仅作诊断性多重集计数，不是正式指标。",
    "formal_scoring_status=not_implemented，formal_metrics=null。",
    "不将 hand rank_multiset 结果用于定位框、桌面出牌、整图识别或自动记牌结论。",
    "本批样本此前已用于开发与检查，不是独立测试集。",
    "零检测且推理成功记为 successful_inference_zero_detections，不是推理失败。",
]


class _IntegrityError(RuntimeError):
    """输入文件在适配过程中发生变化。"""


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _image_size(path: Path) -> tuple[int, int]:
    with Image.open(path) as im:
        return int(im.size[0]), int(im.size[1])


def _ordered(counter: Counter) -> dict:
    """按牌点顺序展开成 {点数: 张数}，保证输出稳定。"""
    return {rank: counter[rank] for rank in RANK_ORDER if counter.get(rank)}


def _add_global(errors: list[str], codes: list[str], code: str, message: str) -> None:
    errors.append(message)
    codes.append(code)


def _load_json(path: Path, label: str, code: str, errors: list[str], codes: list[str]):
    if not path.is_file():
        _add_global(errors, codes, code, f"{label}文件不存在：{path}")
        return None, None
    sha = _sha256(path)
    try:
        return json.loads(path.read_text(encoding="utf-8")), sha
    except Exception as exc:
        _add_global(errors, codes, code, f"{label}读取/解析失败：{type(exc).__name__}: {exc}")
        return None, sha


def _index_by_filename(records, kind: str) -> tuple[dict, set]:
    """按 filename 建索引，返回 (name->record, 重复 name 集合)。"""
    index: dict[str, dict] = {}
    dup: set[str] = set()
    if not isinstance(records, list):
        return index, dup
    for rec in records:
        if not isinstance(rec, dict):
            continue
        name = rec.get("filename")
        if not isinstance(name, str):
            continue
        if name in index:
            dup.add(name)
        else:
            index[name] = rec
    return index, dup


def _check_validation_items(items: list, report: dict, review_items: dict,
                            errors: list[str], codes: list[str]) -> None:
    ids: Counter = Counter()
    filenames: Counter = Counter()
    effective_images: Counter = Counter()
    for entry in items:
        if not isinstance(entry, dict):
            _add_global(errors, codes, RC_REPORT_SCHEMA, "校验报告条目必须是对象")
            continue
        rid, filename = entry.get("review_id"), entry.get("filename")
        if (type(entry.get("confirmation_valid")) is not bool or
            (entry.get("record_status") == "valid_confirmed") is not entry["confirmation_valid"]):
            _add_global(errors, codes, RC_VALIDATION_SUMMARY_MISMATCH,
                        "校验报告 record_status 与 confirmation_valid 不一致")
        if not isinstance(rid, str) or not rid or not isinstance(filename, str) or not filename:
            _add_global(errors, codes, RC_REPORT_SCHEMA, "校验报告条目缺少有效 review_id/filename")
            continue
        ids[rid] += 1
        filenames[filename] += 1
        item = review_items.get(rid)
        if item is not None:
            image = item.get("image")
            image = image if isinstance(image, dict) else {}
            if filename != image.get("filename"):
                _add_global(errors, codes, RC_VALIDATION_FILENAME_MISMATCH,
                            f"校验记录 {rid} 的 filename 与复核图片不一致")
            if entry.get("record_status") == "valid_confirmed" and entry.get("confirmation_valid") is True:
                sha = image.get("sha256")
                if isinstance(sha, str) and sha:
                    effective_images[sha.lower()] += 1

    for rid, count in sorted(ids.items()):
        if count > 1:
            _add_global(errors, codes, RC_VALIDATION_DUPLICATE_ID, f"校验报告 review_id 重复：{rid}")
    for filename, count in sorted(filenames.items()):
        if count > 1:
            _add_global(errors, codes, RC_VALIDATION_DUPLICATE_FILENAME,
                        f"校验报告 filename 重复：{filename}")
    for sha, count in sorted(effective_images.items()):
        if count > 1:
            _add_global(errors, codes, RC_VALIDATION_DUPLICATE_IMAGE,
                        f"同一图片被重复有效确认：SHA-256={sha}")

    valid_records = [entry for entry in items if isinstance(entry, dict)]
    invalid = sum(entry.get("record_status") == "invalid" for entry in valid_records)
    effective = sum(entry.get("confirmation_valid") is True for entry in valid_records)
    total = len(items)
    validation = "valid" if not report.get("global_errors") and invalid == 0 else "invalid"
    completion = ("invalid" if validation == "invalid" else
                  "complete" if total and effective == total else
                  "partial" if effective else "incomplete")
    expected = {
        "total_items": total,
        "effective_confirmations": effective,
        "unreviewed": sum(entry.get("record_status") == "valid_unreviewed" for entry in valid_records),
        "uncertain": sum(entry.get("record_status") == "valid_uncertain" for entry in valid_records),
        "invalid_items": invalid,
        "validation_status": validation,
        "completion_status": completion,
    }
    summary = report.get("summary")
    if not isinstance(summary, dict):
        _add_global(errors, codes, RC_VALIDATION_SUMMARY_MISMATCH, "校验报告 summary 必须是对象")
    else:
        mismatched = [k for k, value in expected.items()
                      if type(summary.get(k)) is not type(value) or summary.get(k) != value]
        if mismatched:
            _add_global(errors, codes, RC_VALIDATION_SUMMARY_MISMATCH,
                        "校验报告 summary 与 items 不一致：" + ", ".join(mismatched))


def _check_source_integrity(before, after, status, errors: list[str], codes: list[str]) -> None:
    if not isinstance(before, dict) or not isinstance(after, dict):
        _add_global(errors, codes, RC_INTEGRITY_SCHEMA, "前后完整性报告必须是对象")
        return
    for label, doc in (("before", before), ("after", after)):
        scan_errors = doc.get("errors")
        if not isinstance(scan_errors, list):
            _add_global(errors, codes, RC_INTEGRITY_SCHEMA, f"{label}.errors 必须是数组")
        elif scan_errors:
            _add_global(errors, codes, RC_INTEGRITY_ERRORS, f"{label}.errors 非空")
    if not isinstance(before.get("root"), str) or not before["root"] or before["root"] != after.get("root"):
        _add_global(errors, codes, RC_INTEGRITY_ROOT, "完整性报告 before/after 根目录不一致")
    changes = after.get("changes")
    if not isinstance(changes, dict) or type(changes.get("changed")) is not bool:
        _add_global(errors, codes, RC_INTEGRITY_SCHEMA, "after.changes.changed 必须是布尔值")
    elif changes["changed"] is not False:
        _add_global(errors, codes, RC_INTEGRITY_CHANGED, "after.changes.changed 不是 false")
    before_files, after_files = before.get("files"), after.get("files")
    if not isinstance(before_files, dict) or not isinstance(after_files, dict):
        _add_global(errors, codes, RC_INTEGRITY_SCHEMA, "前后完整性报告 files 必须是对象")
    else:
        before_count, after_count = before.get("count"), after.get("count")
        if (type(before_count) is not int or before_count < 0 or
            type(after_count) is not int or after_count < 0 or
            before_count != len(before_files) or after_count != len(after_files) or
            before_count != after_count):
            _add_global(errors, codes, RC_INTEGRITY_MISMATCH,
                        "完整性报告 count 必须是与 files 数量及前后扫描一致的非负整数")
    if isinstance(before_files, dict) and isinstance(after_files, dict) and isinstance(changes, dict):
        added = sorted(set(after_files) - set(before_files))
        removed = sorted(set(before_files) - set(after_files))
        modified = sorted(name for name in set(before_files) & set(after_files)
                          if before_files[name] != after_files[name])
        if any(not isinstance(changes.get(k), list) or
               any(not isinstance(name, str) for name in changes[k])
               for k in ("added", "removed", "modified")):
            _add_global(errors, codes, RC_INTEGRITY_SCHEMA, "after.changes 的文件变更列表必须是字符串数组")
        elif (added or removed or modified or
              sorted(changes["added"]) != added or
              sorted(changes["removed"]) != removed or
              sorted(changes["modified"]) != modified or
              changes.get("changed") is not False):
            _add_global(errors, codes, RC_INTEGRITY_MISMATCH,
                        "完整性报告文件清单与 after.changes 不一致或存在变更")
    if after.get("integrity_status") != "verified" or after.get("unchanged") is not True:
        _add_global(errors, codes, RC_INTEGRITY_CHANGED, "after 完整性未核验为 verified/unchanged")
    if "integrity" in after:
        integrity = after["integrity"]
        if not isinstance(integrity, dict):
            _add_global(errors, codes, RC_INTEGRITY_SCHEMA, "after.integrity 必须是对象")
        elif (integrity.get("verified") is not True or integrity.get("unchanged") is not True or
              ("status" in integrity and integrity["status"] != after.get("integrity_status")) or
              ("changes" in integrity and integrity["changes"] != changes)):
            _add_global(errors, codes, RC_INTEGRITY_MISMATCH, "after.integrity 与 after 声明不一致")
    if not isinstance(status, dict):
        _add_global(errors, codes, RC_EVAL_INTEGRITY_MISMATCH,
                    "evaluation_status 缺少完整性声明对象")
    else:
        before_errors = before.get("errors")
        after_errors = after.get("errors")
        if (status.get("integrity_status") != after.get("integrity_status") or
            status.get("integrity_unchanged") is not after.get("unchanged") or
            type(status.get("integrity_before_error_count")) is not int or
            type(status.get("integrity_after_error_count")) is not int or
            status["integrity_before_error_count"] != (len(before_errors) if isinstance(before_errors, list) else None) or
            status["integrity_after_error_count"] != (len(after_errors) if isinstance(after_errors, list) else None)):
            _add_global(errors, codes, RC_EVAL_INTEGRITY_MISMATCH,
                        "evaluation_status 与 after/before 完整性报告不一致")


def _diagnostic_metrics(included: list[dict]) -> dict:
    tp = sum(r["matched_card_count"] for r in included)
    fp = sum(sum(r["extra_in_prediction"].values()) for r in included)
    fn = sum(sum(r["missing_from_prediction"].values()) for r in included)
    denominator = 2 * tp + fp + fn
    return {
        "label": "诊断性多重集计数（非正式指标，不是正式准确率/Precision/Recall/F1）",
        "tp": tp,
        "fp": fp,
        "fn": fn,
        "precision": (tp / (tp + fp)) if (tp + fp) > 0 else None,
        "recall": (tp / (tp + fn)) if (tp + fn) > 0 else None,
        "f1": (2 * tp / denominator) if denominator > 0 else None,
        "scored_items": len(included),
    }


def _load_evaluation_files(run_dir: Path, errors: list[str], codes: list[str]):
    files: dict[str, dict] = {}
    for name in EVALUATION_FILES:
        p = run_dir / name
        data, sha = _load_json(p, f"评估产物 {name}", RC_EVAL_FILE_MISSING, errors, codes)
        files[name] = {"path": str(p), "sha256": sha, "data": data}
    return files


def _check_inputs_unchanged(before: dict) -> list[str]:
    changed: list[str] = []
    for path, sha in before.items():
        if sha is None:
            continue
        if _sha256(Path(path)) != sha:
            changed.append(path)
    return changed


def _project_root(run_dir: Path, protocol: Optional[dict]) -> Path:
    cwd = None
    if isinstance(protocol, dict):
        inv = protocol.get("invocation") or {}
        if isinstance(inv, dict) and isinstance(inv.get("cwd"), str):
            cwd = inv["cwd"]
    if cwd:
        return Path(cwd)
    return run_dir.parents[1]


def _build_code_provenance(preds, protocol, project_root: Path) -> dict:
    recorded_rec = {}
    if isinstance(preds, dict):
        pipe = preds.get("pipeline") or {}
        if isinstance(pipe, dict) and isinstance(pipe.get("recognition_source_sha256"), dict):
            recorded_rec = dict(pipe["recognition_source_sha256"])
    hashes = {}
    if isinstance(protocol, dict) and isinstance(protocol.get("hashes"), dict):
        hashes = protocol["hashes"]

    mismatches: list[str] = []
    all_match = True
    for rel, rec in sorted(recorded_rec.items()):
        p = project_root / rel
        cur = _sha256(p) if p.is_file() else None
        if cur != rec:
            all_match = False
            mismatches.append(rel)

    eval_script_recorded = hashes.get("evaluation_script_sha256")
    eval_test_recorded = hashes.get("evaluation_test_sha256")
    eval_script_path = project_root / "tools" / "evaluate_real_baseline.py"
    eval_test_path = project_root / "tests" / "test_real_baseline_evaluator.py"
    eval_script_current = _sha256(eval_script_path) if eval_script_path.is_file() else None
    eval_test_current = _sha256(eval_test_path) if eval_test_path.is_file() else None
    eval_script_matches = eval_script_recorded is not None and eval_script_recorded == eval_script_current
    eval_test_matches = eval_test_recorded is not None and eval_test_recorded == eval_test_current

    limitations: list[str] = []
    if all_match:
        limitations.append("识别源码哈希与当前代码一致：可证明 predictions 对应当前识别代码版本。")
    else:
        limitations.append(
            "识别源码哈希与当前代码不一致（provenance mismatch）：不能默认为同一识别代码版本。"
        )
    if not eval_script_matches:
        limitations.append(
            "evaluation_script_sha256 与当前 tools/evaluate_real_baseline.py 不一致："
            "只能证明预测对应识别代码版本，不能宣称使用了当前评估包装脚本版本。"
        )
    if not eval_test_matches:
        limitations.append(
            "evaluation_test_sha256 与当前 tests/test_real_baseline_evaluator.py 不一致。"
        )

    return {
        "project_root_used": str(project_root),
        "recognition_source_sha256_recorded": recorded_rec,
        "recognition_source_current_match": all_match,
        "recognition_provenance_mismatches": mismatches,
        "evaluation_script_sha256_recorded": eval_script_recorded,
        "evaluation_script_current_sha256": eval_script_current,
        "evaluation_script_matches": eval_script_matches,
        "evaluation_test_sha256_recorded": eval_test_recorded,
        "evaluation_test_current_sha256": eval_test_current,
        "evaluation_test_matches": eval_test_matches,
        "limitations": limitations,
    }


def _extract_roi_predictions(roi_record: dict):
    """返回 (ranks, status_counts, invalid_msgs) 或 (None, None, 错误)。"""
    run = roi_record.get("run") if isinstance(roi_record, dict) else None
    if not isinstance(run, dict):
        return None, None, [f"ROI 记录缺少 run 对象"]
    result = run.get("result")
    if not isinstance(result, dict):
        return None, None, [f"ROI 记录缺少 run.result 对象"]
    results = result.get("results")
    if not isinstance(results, list):
        return None, None, [f"run.result.results 不是数组"]
    ranks: list[str] = []
    status_counts: Counter = Counter()
    invalid: list[str] = []
    for i, res in enumerate(results):
        if not isinstance(res, dict):
            invalid.append(f"第 {i + 1} 条检测结果不是对象")
            continue
        status_counts[res.get("status", "UNKNOWN")] += 1
        rank = res.get("rank")
        if rank in _RANK_SET:
            ranks.append(rank)
        else:
            invalid.append(f"第 {i + 1} 条检测结果含非法牌点：{rank!r}")
    return ranks, status_counts, invalid


def _human_multiset(review_item: dict):
    human = review_item.get("human_review") if isinstance(review_item, dict) else None
    if not isinstance(human, dict):
        return None, ["human_review 缺失或不是对象"]
    ranks, errors = validate_rank_multiset(human.get("ranks"), allow_empty=False)
    return ranks, errors


def _compare(human: list[str], predicted: list[str]) -> dict:
    h, p = Counter(human), Counter(predicted)
    common = h & p
    return {
        "human_multiset": _ordered(h),
        "predicted_multiset": _ordered(p),
        "human_card_count": sum(h.values()),
        "predicted_card_count": sum(p.values()),
        "matched_card_count": sum(common.values()),
        "exact_match": h == p,
        "missing_from_prediction": _ordered(h - p),
        "extra_in_prediction": _ordered(p - h),
    }


def adapt_review(review_json, validation_report, evaluation_run_dir, output_dir) -> dict:
    review_path = Path(review_json).resolve()
    report_path = Path(validation_report).resolve()
    run_dir = Path(evaluation_run_dir).resolve()
    out = Path(output_dir).resolve()
    if out.exists():
        raise FileExistsError(f"输出目录已存在，拒绝覆盖：{out}")

    global_errors: list[str] = []
    global_codes: list[str] = []

    review, review_sha = _load_json(review_path, "复核 JSON", RC_REVIEW_MISSING, global_errors, global_codes)
    report, report_sha = _load_json(report_path, "校验报告", RC_REPORT_MISSING, global_errors, global_codes)
    eval_files = _load_evaluation_files(run_dir, global_errors, global_codes)

    input_hashes: dict[str, Optional[str]] = {}
    if review_sha:
        input_hashes[str(review_path)] = review_sha
    if report_sha:
        input_hashes[str(report_path)] = report_sha
    for name, meta in eval_files.items():
        if meta["sha256"]:
            input_hashes[meta["path"]] = meta["sha256"]

    # schema 校验
    if review is not None and (not isinstance(review, dict) or review.get("schema_version") != REVIEW_SCHEMA_VERSION):
        _add_global(global_errors, global_codes, RC_REVIEW_SCHEMA, f"复核 JSON schema_version 必须为 {REVIEW_SCHEMA_VERSION}")
    if report is not None and (not isinstance(report, dict) or report.get("schema_version") != VALIDATION_SCHEMA_VERSION):
        _add_global(global_errors, global_codes, RC_REPORT_SCHEMA, f"校验报告 schema_version 必须为 {VALIDATION_SCHEMA_VERSION}")

    report_items: list = []
    if report is not None and isinstance(report, dict):
        if report.get("schema_version") == VALIDATION_SCHEMA_VERSION:
            summary = report.get("summary")
            summary = summary if isinstance(summary, dict) else {}
            if summary.get("validation_status") != "valid":
                _add_global(global_errors, global_codes, RC_REPORT_NOT_VALID, "校验报告整体状态不是 valid，拒绝纳入任何记录")
            if report.get("global_errors"):
                _add_global(global_errors, global_codes, RC_REPORT_NOT_VALID, "校验报告存在 global_errors，拒绝纳入任何记录")
            if review_sha and report.get("review_json_sha256") != review_sha:
                _add_global(global_errors, global_codes, RC_REPORT_HASH_MISMATCH, "校验报告绑定的复核 JSON 哈希与当前文件不一致，复核文件可能已被修改")
            raw = report.get("items")
            if not isinstance(raw, list):
                _add_global(global_errors, global_codes, RC_REPORT_SCHEMA, "校验报告的 items 必须是数组")
            else:
                report_items = raw

    # review scope 顶层校验
    if review is not None and isinstance(review, dict):
        scope = review.get("scope") or {}
        if scope.get("region") != "hand" or scope.get("content") != "rank_multiset":
            _add_global(global_errors, global_codes, RC_REVIEW_SCOPE_MISMATCH, "复核 JSON 顶层 scope 必须为 hand/rank_multiset")

    # 评估运行状态前置校验
    status_data = eval_files["evaluation_status.json"]["data"]
    if status_data is not None:
        if not isinstance(status_data, dict) or status_data.get("status") != "completed":
            _add_global(global_errors, global_codes, RC_EVAL_NOT_COMPLETED, "评估运行状态不是 completed")
        elif status_data.get("integrity_status") != "verified" or status_data.get("integrity_unchanged") is not True:
            _add_global(global_errors, global_codes, RC_EVAL_INTEGRITY_NOT_VERIFIED, "评估运行完整性不是 verified/unchanged")

    _check_source_integrity(eval_files["source_integrity_before.json"]["data"],
                            eval_files["source_integrity_after.json"]["data"],
                            status_data, global_errors, global_codes)

    protocol = eval_files["evaluation_protocol.json"]["data"]
    roi_rule = protocol.get("roi_rule") if isinstance(protocol, dict) else None
    if not isinstance(roi_rule, dict) or roi_rule.get("source") not in ("regions.hand", "标注 regions.hand"):
        _add_global(global_errors, global_codes, RC_ROI_SCOPE_MISMATCH,
                    "评估协议 roi_rule.source 必须明确为 regions.hand")
    preds = eval_files["predictions.json"]["data"]
    manifest_data = eval_files["image_manifest.json"]["data"]

    project_root = _project_root(run_dir, protocol if isinstance(protocol, dict) else None)
    code_provenance = _build_code_provenance(preds, protocol, project_root)

    manifest_index, manifest_dup = {}, set()
    if manifest_data is not None and isinstance(manifest_data, dict):
        manifest_index, manifest_dup = _index_by_filename(manifest_data.get("images"), "manifest")
    else:
        _add_global(global_errors, global_codes, RC_EVAL_FILE_MISSING, "image_manifest.json 结构非法")

    roi_index, roi_dup = {}, set()
    if preds is not None and isinstance(preds, dict):
        roi_index, roi_dup = _index_by_filename(preds.get("roi_diagnostic"), "roi")
        if not isinstance(preds.get("roi_diagnostic"), list):
            _add_global(global_errors, global_codes, RC_EVAL_FILE_MISSING, "predictions.json 的 roi_diagnostic 必须是数组")
    else:
        _add_global(global_errors, global_codes, RC_EVAL_FILE_MISSING, "predictions.json 结构非法")

    # 复核条目索引与重复检测
    review_items: dict[str, dict] = {}
    review_id_dup: set[str] = set()
    review_filename_dup: set[str] = set()
    if review is not None and isinstance(review, dict) and isinstance(review.get("items"), list):
        id_counter: Counter = Counter()
        fn_counter: Counter = Counter()
        raw_items = [i for i in review["items"] if isinstance(i, dict)]
        for item in raw_items:
            rid = item.get("review_id")
            if isinstance(rid, str):
                id_counter[rid] += 1
            fn = (item.get("image") or {}).get("filename")
            if isinstance(fn, str):
                fn_counter[fn] += 1
        review_id_dup = {rid for rid, c in id_counter.items() if c > 1}
        review_filename_dup = {fn for fn, c in fn_counter.items() if c > 1}
        for item in raw_items:
            rid = item.get("review_id")
            if isinstance(rid, str) and rid not in review_id_dup:
                review_items[rid] = item

    if isinstance(report, dict) and report.get("schema_version") == VALIDATION_SCHEMA_VERSION:
        _check_validation_items(report_items, report, review_items, global_errors, global_codes)

    # 同一图片绑定多个有效复核记录
    valid_reports = {it["review_id"]: it for it in report_items
                     if isinstance(it, dict) and isinstance(it.get("review_id"), str)
                     and it.get("record_status") == "valid_confirmed"
                     and it.get("confirmation_valid") is True}
    img_binding: dict = {}
    multi_bound_ids: set[str] = set()
    for rid, item in review_items.items():
        human = item.get("human_review") or {}
        if human.get("review_status") == "confirmed" and rid in valid_reports:
            img = item.get("image") or {}
            key = (img.get("filename"), img.get("sha256"))
            img_binding.setdefault(key, []).append(rid)
    for rids in img_binding.values():
        if len(rids) > 1:
            multi_bound_ids.update(rids)

    source_images: dict[str, dict] = {}

    def read_source_image(item: dict, manifest_image: dict):
        path = manifest_image.get("path")
        key = str(path)
        if key in source_images:
            return source_images[key]
        entry = {"filename": manifest_image.get("filename"), "path": path}
        p = Path(path)
        if p.is_file():
            entry["sha256"] = _sha256(p)
            input_hashes[str(p)] = entry["sha256"]
            try:
                entry["width"], entry["height"] = _image_size(p)
            except Exception:
                entry["width"] = entry["height"] = None
        else:
            entry["sha256"] = None
            entry["width"] = entry["height"] = None
        source_images[key] = entry
        return entry

    blocked = bool(global_errors)
    included: list[dict] = []
    excluded: list[dict] = []

    for entry in report_items:
        entry = entry if isinstance(entry, dict) else {}
        rid = entry.get("review_id")
        filename = entry.get("filename")
        base = {"review_id": rid, "filename": filename}
        reasons: list[tuple[str, str]] = []

        if blocked:
            reasons.append((global_codes[0] if global_codes else RC_REPORT_NOT_VALID, "；".join(global_errors)))
        else:
            if entry.get("record_status") != "valid_confirmed" or entry.get("confirmation_valid") is not True:
                reasons.append((RC_NOT_VALID_CONFIRMED, f"校验状态为 {entry.get('record_status')}，不是有效人工确认"))
            if isinstance(rid, str) and rid in review_id_dup:
                reasons.append((RC_DUPLICATE_REVIEW_ID, f"重复 review_id：{rid}"))
            item = review_items.get(rid) if isinstance(rid, str) else None
            if item is None:
                reasons.append((RC_REVIEW_ITEM_MISSING, "复核 JSON 中找不到对应条目"))
            else:
                fn = (item.get("image") or {}).get("filename")
                if fn in review_filename_dup:
                    reasons.append((RC_DUPLICATE_REVIEW_FILENAME, f"重复复核 filename：{fn}"))
                if rid in multi_bound_ids:
                    reasons.append((RC_IMAGE_BINDING_MULTIPLE, "同一图片绑定多个有效复核记录"))
                human = item.get("human_review") or {}
                if human.get("review_status") != "confirmed":
                    reasons.append((RC_REVIEW_NOT_CONFIRMED, "复核 JSON 中该条目不是 confirmed"))
                if human.get("scope") != "hand" or human.get("content") != "rank_multiset":
                    reasons.append((RC_SCOPE_CONTENT_MISMATCH, "复核 scope/content 不是 hand/rank_multiset"))

                human_ranks, rank_errors = _human_multiset(item)
                if human_ranks is None:
                    reasons.append((RC_HUMAN_RANK_INVALID, "人工确认点数非法：" + "；".join(rank_errors)))
                else:
                    if sorted(human_ranks) != sorted(entry.get("confirmed_ranks") or []):
                        reasons.append((RC_RANK_MISMATCH_WITH_VALIDATION, "复核 JSON 的人工点数与校验报告不一致"))

                img = item.get("image") or {}
                manifest_image = manifest_index.get(fn)
                if fn in manifest_dup:
                    reasons.append((RC_DUPLICATE_MANIFEST_FILENAME, f"manifest 中 filename 重复：{fn}"))
                elif manifest_image is None:
                    reasons.append((RC_MANIFEST_BINDING_MISSING, f"manifest 中找不到 filename：{fn}"))
                else:
                    if manifest_image.get("sha256") != img.get("sha256") or manifest_image.get("width") != img.get("width") or manifest_image.get("height") != img.get("height"):
                        reasons.append((RC_MANIFEST_IMAGE_MISMATCH, "manifest 图片哈希/尺寸与复核记录不一致"))
                    src = read_source_image(item, manifest_image)
                    if src.get("sha256") != img.get("sha256"):
                        reasons.append((RC_IMAGE_SHA_MISMATCH, "当前源截图 SHA-256 与复核记录不一致"))
                    elif (src.get("width"), src.get("height")) != (img.get("width"), img.get("height")):
                        reasons.append((RC_IMAGE_DIMENSION_MISMATCH, "当前源截图尺寸与复核记录不一致"))

                roi_record = roi_index.get(fn)
                if fn in roi_dup:
                    reasons.append((RC_DUPLICATE_ROI_FILENAME, f"roi_diagnostic 中 filename 重复：{fn}"))
                elif roi_record is None:
                    reasons.append((RC_ROI_BINDING_MISSING, f"roi_diagnostic 中找不到 filename：{fn}"))

                # ROI 来源和 box 均需与复核手牌区域一致。
                if roi_record is not None and not reasons:
                    region = roi_record.get("region")
                    if (not isinstance(region, dict) or region.get("source") != "regions.hand" or
                        ("region_name" in roi_record and
                         (not isinstance(roi_record["region_name"], str) or
                          roi_record["region_name"] != "hand"))):
                        reasons.append((RC_ROI_SCOPE_MISMATCH, "ROI 来源不是 regions.hand/hand"))
                if roi_record is not None and not reasons:
                    review_box = (item.get("roi") or {}).get("box")
                    pred_box = region.get("box")
                    if review_box != pred_box or review_box != roi_record.get("region_raw"):
                        reasons.append((RC_ROI_BOX_MISMATCH, "复核 ROI box 与评估 ROI box 不一致"))

                # ROI 推理状态
                predicted_ranks: list[str] = []
                status_counts: Counter = Counter()
                inference_status = None
                disposition = None
                boxes_found = None
                if roi_record is not None and not reasons:
                    run = roi_record.get("run") or {}
                    inference_status = roi_record.get("status")
                    run_ok = run.get("ok")
                    exception = run.get("exception")
                    if inference_status != "inference_ok" or run_ok is not True:
                        reasons.append((RC_ROI_INFERENCE_FAILED, f"ROI 推理未成功：status={inference_status!r} ok={run_ok!r} exception={exception!r}"))
                    else:
                        predicted_ranks, status_counts, invalid_msgs = _extract_roi_predictions(roi_record)
                        if predicted_ranks is None:
                            reasons.append((RC_ROI_RESULT_STRUCTURE_INVALID, "；".join(invalid_msgs)))
                        elif invalid_msgs:
                            reasons.append((RC_PREDICTION_RANK_INVALID, "识别器输出含非法牌点：" + "；".join(invalid_msgs)))
                        else:
                            result = (roi_record.get("run") or {}).get("result") or {}
                            boxes_found = result.get("boxes_found")
                            disposition = "successful_inference_zero_detections" if not predicted_ranks else "detections_present"

        if reasons:
            excluded.append({
                **base,
                "reason_code": reasons[0][0],
                "reason_codes": [c for c, _ in reasons],
                "reason": "；".join(m for _, m in reasons),
            })
            continue

        # 组装纳入条目
        cmp = _compare(human_ranks, predicted_ranks)
        roi_record_final = roi_index[fn]
        item_final = review_items[rid]
        img_final = item_final.get("image") or {}
        manifest_image_final = manifest_index[fn]
        src_final = source_images[str(manifest_image_final.get("path"))]
        included.append({
            "review_id": rid,
            "filename": fn,
            **cmp,
            "inference": {
                "roi_status": inference_status,
                "run_ok": True,
                "exception": (roi_record_final.get("run") or {}).get("exception"),
                "boxes_found": boxes_found,
                "results_count": len(predicted_ranks),
                "detection_disposition": disposition,
            },
            "prediction_status_counts": {
                s: status_counts.get(s, 0) for s in ("CONFIRMED", "REVIEW", "FAILED")
            } | {s: status_counts[s] for s in sorted(status_counts) if s not in ("CONFIRMED", "REVIEW", "FAILED")},
            "binding_evidence": {
                "image_sha256": img_final.get("sha256"),
                "width": img_final.get("width"),
                "height": img_final.get("height"),
                "source_relative_path": img_final.get("source_relative_path"),
                "source_image_path": src_final.get("path"),
                "source_image_current_sha256": src_final.get("sha256"),
                "source_image_current_width": src_final.get("width"),
                "source_image_current_height": src_final.get("height"),
                "source_image_matches": src_final.get("sha256") == img_final.get("sha256") and (src_final.get("width"), src_final.get("height")) == (img_final.get("width"), img_final.get("height")),
                "manifest_sha256": manifest_image_final.get("sha256"),
                "manifest_width": manifest_image_final.get("width"),
                "manifest_height": manifest_image_final.get("height"),
                "roi_box_review": (item_final.get("roi") or {}).get("box"),
                "roi_box_prediction": (roi_record_final.get("region") or {}).get("box"),
                "roi_box_matches": (item_final.get("roi") or {}).get("box") == (roi_record_final.get("region") or {}).get("box"),
                "roi_region_source": (roi_record_final.get("region") or {}).get("source"),
            },
        })

    evaluation_status = EVAL_STATUS_DIAGNOSTIC if included else EVAL_STATUS_NOT_EVALUABLE

    diagnostic_metrics = _diagnostic_metrics(included) if included else None

    result = {
        "schema_version": DIAGNOSTIC_SCHEMA_VERSION,
        "report_kind": REPORT_KIND,
        "generated_at": datetime.now().astimezone().isoformat(),
        "scope": {"region": "hand", "content": "rank_multiset"},
        "limited_to": LIMITED_TO,
        "evaluation_status": evaluation_status,
        "formal_scoring_status": FORMAL_SCORING_NOT_IMPLEMENTED,
        "formal_metrics": None,
        "diagnostic_metrics": diagnostic_metrics,
        "inputs": {
            "review_json": {"path": str(review_path), "sha256": review_sha},
            "validation_report": {"path": str(report_path), "sha256": report_sha},
            "evaluation_run_dir": str(run_dir),
            "evaluation_files": {
                name: {"path": meta["path"], "sha256": meta["sha256"]} for name, meta in eval_files.items()
            },
            "source_images": [source_images[k] for k in sorted(source_images)],
        },
        "code_provenance": code_provenance,
        "global_errors": global_errors,
        "global_error_codes": global_codes,
        "summary": {
            "total_items": len(report_items),
            "included_items": len(included),
            "excluded_items": len(excluded),
            "exact_match_items": sum(1 for r in included if r["exact_match"]),
        },
        "included": included,
        "excluded": excluded,
        "boundary_declarations": BOUNDARY_DECLARATIONS,
    }

    # 只读保证：先写临时目录，再核对输入哈希，最后原子改名。
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = Path(tempfile.mkdtemp(prefix=out.name + ".tmp-", dir=str(out.parent)))
    try:
        (tmp / "hand_rank_multiset_diagnostic.json").write_text(
            json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        (tmp / "hand_rank_multiset_diagnostic.md").write_text(_render_md(result), encoding="utf-8")
        changed = _check_inputs_unchanged(input_hashes)
        if changed:
            raise _IntegrityError("输入文件在适配过程中被修改：" + "；".join(changed))
        if out.exists():
            raise FileExistsError(f"输出目录已存在，拒绝覆盖：{out}")
        os.rename(tmp, out)
    except BaseException:
        shutil.rmtree(tmp, ignore_errors=True)
        raise
    return result


def _render_md(result: dict) -> str:
    s = result["summary"]
    lines = [
        "# 手牌点数多重集识别诊断报告",
        "",
        result["limited_to"],
        "",
        f"- report_kind：{result['report_kind']}",
        f"- evaluation_status：{result['evaluation_status']}",
        f"- formal_scoring_status：{result['formal_scoring_status']}",
        f"- formal_metrics：null",
        "",
        f"- 总条目：{s['total_items']}",
        f"- 纳入：{s['included_items']}",
        f"- 排除：{s['excluded_items']}",
        f"- 与 ROI 推理完全一致：{s['exact_match_items']}",
    ]
    dm = result["diagnostic_metrics"]
    if dm:
        lines += [
            "",
            "## 诊断性多重集计数（非正式）",
            f"- TP={dm['tp']} FP={dm['fp']} FN={dm['fn']}",
            f"- precision={dm['precision']} recall={dm['recall']} f1={dm['f1']}",
        ]
    if result["global_errors"]:
        lines += ["", "## 全局错误"] + [f"- {e}" for e in result["global_errors"]]
    if result["code_provenance"].get("limitations"):
        lines += ["", "## 代码溯源限制"] + [f"- {e}" for e in result["code_provenance"]["limitations"]]
    lines += ["", "## 纳入条目"]
    for r in result["included"]:
        flag = "一致" if r["exact_match"] else f"不一致，缺 {r['missing_from_prediction']}，多 {r['extra_in_prediction']}"
        lines.append(f"- {r['filename'] or r['review_id']}：{flag}（{r['inference']['detection_disposition']}）")
    lines += ["", "## 排除条目"]
    for r in result["excluded"]:
        lines.append(f"- {r['filename'] or r['review_id']}：{r['reason_code']} {r['reason']}")
    return "\n".join(lines) + "\n"


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "人工手牌复核结果与既有评估运行目录中 ROI 推理产物的只读多重集对照诊断。"
            "读取 predictions.json 等既有产物，不会重新运行识别器。"
        )
    )
    parser.add_argument("review_json", help="导出的 review_result.json")
    parser.add_argument("validation_report", help="validate 生成的 validation_report.json")
    parser.add_argument("output_dir", help="全新的诊断输出目录")
    parser.add_argument(
        "--evaluation-run-dir",
        required=True,
        help="既有评估运行目录（必填），读取其中已生成的 predictions.json 等 6 个产物；只读，不重跑识别器",
    )
    args = parser.parse_args(list(argv) if argv is not None else None)
    try:
        result = adapt_review(args.review_json, args.validation_report, args.evaluation_run_dir, args.output_dir)
    except FileExistsError as exc:
        print(f"ERROR: output directory already exists: {exc}", file=sys.stderr)
        return OUTPUT_EXISTS_CODE
    except _IntegrityError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return INVALID_INPUT_CODE
    except Exception as exc:
        print(f"ERROR: {type(exc).__name__}: {exc}", file=sys.stderr)
        return INVALID_INPUT_CODE
    if result["global_errors"]:
        print(f"blocked={len(result['global_errors'])} output_dir={Path(args.output_dir).resolve()}", file=sys.stderr)
        return INVALID_INPUT_CODE
    s = result["summary"]
    print(
        f"report_kind={result['report_kind']} evaluation_status={result['evaluation_status']} "
        f"included={s['included_items']} excluded={s['excluded_items']} "
        f"exact_match={s['exact_match_items']} output_dir={Path(args.output_dir).resolve()}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
