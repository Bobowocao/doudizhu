"""人工手牌复核结果与评估器 ROI 推理产物对照诊断测试（全部合成数据 + pytest 临时目录，不触碰真实数据）。"""
import copy
import hashlib
import json
import sys
from pathlib import Path

import numpy as np
import pytest

PROJECT_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT_ROOT))

from tests.test_hand_review_tool import (
    _confirm,
    _make_project,
    _prepare,
    _read_review,
    _review_path,
    _validate,
    _write_image,
    _write_review,
)
from vision.image_io import write_image
import tools.adapt_hand_review as adapter
from tools.adapt_hand_review import (
    DIAGNOSTIC_SCHEMA_VERSION,
    EVAL_STATUS_DIAGNOSTIC,
    EVAL_STATUS_NOT_EVALUABLE,
    REPORT_KIND,
    _IntegrityError,
    adapt_review,
    main,
)

JIA = "截图_甲.jpg"
YI = "截图_乙.jpg"
DEFAULT_RANKS = ["大王", "小王", "A", "A", "K", "10"]


def _sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def _setup(tmp_path, confirm_first=True, first_ranks=None):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    if confirm_first:
        jia = next(i for i in review["items"] if i["image"]["filename"] == JIA)
        _confirm(jia, ranks=first_ranks)
    _write_review(_review_path(out), review)
    report = _validate(tmp_path, _review_path(out), root, "校验输出")
    return root, out, review, tmp_path / "校验输出" / "validation_report.json"


def _diag(tmp_path, out, report_path, run_dir, name="诊断输出"):
    return adapt_review(_review_path(out), report_path, run_dir, tmp_path / name)


def _make_eval_run(tmp_path, root, review, roi_preds=None, *,
                   status=None, recognition_hashes=None, eval_script_hash=None,
                   eval_test_hash=None, manifest_extra=None, roi_extra=None,
                   roi_overrides=None, omit_roi=()):
    run_dir = tmp_path / "eval_run"
    run_dir.mkdir(parents=True)
    prov_root = tmp_path / "prov_root"
    (prov_root / "vision").mkdir(parents=True)
    (prov_root / "tools").mkdir(parents=True)
    (prov_root / "tests").mkdir(parents=True)
    vision_init = prov_root / "vision" / "__init__.py"
    vision_init.write_text("# synthetic vision\n", encoding="utf-8")
    eval_script = prov_root / "tools" / "evaluate_real_baseline.py"
    eval_script.write_text("# synthetic eval\n", encoding="utf-8")
    eval_test = prov_root / "tests" / "test_real_baseline_evaluator.py"
    eval_test.write_text("# synthetic test\n", encoding="utf-8")

    rec_hashes = recognition_hashes if recognition_hashes is not None else {"vision/__init__.py": _sha(vision_init)}
    esc = eval_script_hash if eval_script_hash is not None else _sha(eval_script)
    etc = eval_test_hash if eval_test_hash is not None else _sha(eval_test)

    images = []
    roi_diag = []
    seen = set()
    roi_preds = roi_preds or {}
    for item in review["items"]:
        fn = item["image"]["filename"]
        if fn in seen:
            continue
        seen.add(fn)
        img = item["image"]
        abs_img = root / img["source_relative_path"]
        images.append({"filename": fn, "path": str(abs_img), "exists": True,
                       "sha256": img["sha256"], "width": img["width"], "height": img["height"],
                       "decodable": True, "format": Path(fn).suffix, "input_errors": []})
        if fn in omit_roi:
            continue
        override = (roi_overrides or {}).get(fn, {})
        box = list(override["box"]) if "box" in override else list(item["roi"]["box"])
        status_val = override.get("status", "inference_ok")
        ok = override.get("ok", True)
        exception = override.get("exception", None)
        if "run_result" in override:
            result = override["run_result"]
        else:
            results = override.get("results")
            if results is None:
                ranks = roi_preds.get(fn, [])
                results = [{"rank": r, "confidence": 0.9, "bbox": [0, 0, 10, 10], "status": "CONFIRMED"} for r in ranks]
            result = {"image_path": str(abs_img), "width": img["width"], "height": img["height"],
                      "resolution": [img["width"], img["height"]],
                      "boxes_found": len(results) if isinstance(results, list) else 0,
                      "boxes_dropped": 0, "results": results, "debug": [], "dropped_candidates": []}
        roi_diag.append({
            "filename": fn, "image": fn,
            "region": {"source": "regions.hand", "box": box},
            "region_raw": box,
            "status": status_val, "reason": None, "crop_path": None,
            "source_offset": box[:2],
            "run": {"image_path": str(abs_img), "ok": ok, "ran": True, "exception": exception, "result": result},
        })
    if manifest_extra:
        images = images + manifest_extra
    if roi_extra:
        roi_diag = roi_diag + roi_extra

    predictions = {
        "pipeline": {"recognition_source_sha256": rec_hashes},
        "full_image": [],
        "roi_diagnostic": roi_diag,
        "metric_kind": "machine_reference_diagnostic_roi_non_formal",
    }
    protocol = {
        "protocol_version": "real-baseline-evaluation-v1",
        "hashes": {"evaluation_script_sha256": esc, "evaluation_test_sha256": etc},
        "invocation": {"cwd": str(prov_root)},
        "roi_rule": {"source": "标注 regions.hand"},
    }
    status_doc = {"status": "completed", "integrity_status": "verified", "integrity_unchanged": True,
                  "integrity_before_error_count": 0, "integrity_after_error_count": 0}
    if status:
        status_doc.update(status)

    def _w(name, obj):
        (run_dir / name).write_text(json.dumps(obj, ensure_ascii=False, indent=2), encoding="utf-8")

    _w("image_manifest.json", {"generated_at": "2026-11-06T00:00:00+08:00", "images": images,
                               "same_hash_groups": {}, "input_errors": []})
    _w("predictions.json", predictions)
    _w("evaluation_protocol.json", protocol)
    _w("evaluation_status.json", status_doc)
    _w("source_integrity_before.json", {"root": str(root), "files": {}, "count": 0, "errors": []})
    _w("source_integrity_after.json", {"root": str(root), "files": {}, "count": 0, "errors": [],
                                       "unchanged": True, "integrity_status": "verified",
                                       "changes": {"changed": False, "added": [], "removed": [], "modified": []},
                                       "integrity": {"verified": True, "unchanged": True}})
    return run_dir


def _write_fake_valid_report(review_path, review, report_path, confirmed_ids):
    items = []
    for item in review["items"]:
        rid = item["review_id"]
        conf = rid in confirmed_ids
        items.append({
            "review_id": rid,
            "filename": item["image"]["filename"],
            "review_status": item["human_review"]["review_status"],
            "record_status": "valid_confirmed" if conf else "valid_unreviewed",
            "confirmation_valid": conf,
            "confirmed_ranks": list(item["human_review"].get("ranks") or []) if conf else [],
            "reviewer_id": item["human_review"].get("reviewer_id"),
            "errors": [],
        })
    report = {
        "schema_version": "hand-review-validation-v1",
        "review_json": str(review_path),
        "review_json_sha256": _sha(review_path),
        "project_root": str(review_path.parent.parent),
        "scope": {"region": "hand", "content": "rank_multiset"},
        "summary": {"total_items": len(items), "effective_confirmations": sum(i["confirmation_valid"] for i in items),
                    "unreviewed": sum(i["record_status"] == "valid_unreviewed" for i in items),
                    "uncertain": 0, "invalid_items": 0,
                    "structurally_valid_items": len(items),
                    "validation_status": "valid", "completion_status": "complete" if all(i["confirmation_valid"] for i in items) else "partial"},
        "items": items,
        "global_errors": [],
    }
    report_path.parent.mkdir(parents=True, exist_ok=True)
    report_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    return report_path


def _all_input_paths(root, out, report_path, run_dir):
    paths = [_review_path(out), report_path]
    for name in ("predictions.json", "image_manifest.json", "evaluation_protocol.json",
                 "evaluation_status.json", "source_integrity_before.json", "source_integrity_after.json"):
        paths.append(run_dir / name)
    for raw in (root / "dataset" / "raw").iterdir():
        if raw.is_file():
            paths.append(raw)
    return paths


# ---------- 迁移自旧适配器测试（断言不弱化，仅改预测来源） ----------

def test_only_confirmed_valid_items_are_included_and_others_excluded_with_reason(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    result = _diag(tmp_path, out, rp, run_dir)

    assert result["schema_version"] == DIAGNOSTIC_SCHEMA_VERSION
    assert result["report_kind"] == REPORT_KIND
    assert result["evaluation_status"] == EVAL_STATUS_DIAGNOSTIC
    assert result["global_errors"] == []
    assert result["summary"]["included_items"] == 1
    assert result["summary"]["excluded_items"] == 1
    assert result["included"][0]["exact_match"] is True
    assert result["included"][0]["human_multiset"] == {"大王": 1, "小王": 1, "A": 2, "K": 1, "10": 1}
    assert result["included"][0]["predicted_multiset"] == {"大王": 1, "小王": 1, "A": 2, "K": 1, "10": 1}
    assert result["excluded"][0]["reason_code"] == "not_valid_confirmed"
    assert "valid_unreviewed" in result["excluded"][0]["reason"]
    assert (tmp_path / "诊断输出" / "hand_rank_multiset_diagnostic.json").is_file()
    assert (tmp_path / "诊断输出" / "hand_rank_multiset_diagnostic.md").is_file()


def test_mismatch_reports_missing_and_extra_ranks(tmp_path):
    root, out, review, rp = _setup(tmp_path, first_ranks=["大王", "A", "A", "K", "Q"])
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: ["大王", "小王", "A", "A", "K", "10"]})
    result = _diag(tmp_path, out, rp, run_dir)

    row = result["included"][0]
    assert row["exact_match"] is False
    assert row["missing_from_prediction"] == {"Q": 1}
    assert row["extra_in_prediction"] == {"小王": 1, "10": 1}
    assert row["matched_card_count"] == 4
    assert result["summary"]["exact_match_items"] == 0


def test_no_formal_metrics_are_emitted(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    result = _diag(tmp_path, out, rp, run_dir)

    assert result["formal_metrics"] is None
    assert result["formal_scoring_status"] == "not_implemented"
    assert result["diagnostic_metrics"] is not None
    assert "非正式" in result["diagnostic_metrics"]["label"]
    text = (tmp_path / "诊断输出" / "hand_rank_multiset_diagnostic.json").read_text(encoding="utf-8")
    assert '"formal_metrics": null' in text


def test_all_unreviewed_yields_not_evaluable(tmp_path):
    root, out, review, rp = _setup(tmp_path, confirm_first=False)
    run_dir = _make_eval_run(tmp_path, root, review)
    result = _diag(tmp_path, out, rp, run_dir)

    assert result["summary"]["included_items"] == 0
    assert result["summary"]["excluded_items"] == 2
    assert result["evaluation_status"] == EVAL_STATUS_NOT_EVALUABLE
    assert result["diagnostic_metrics"] is None
    assert result["formal_metrics"] is None


def test_inputs_are_not_modified(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    before = {str(p): _sha(p) for p in _all_input_paths(root, out, rp, run_dir)}
    _diag(tmp_path, out, rp, run_dir)
    after = {str(p): _sha(p) for p in _all_input_paths(root, out, rp, run_dir)}
    assert before == after


def test_review_modified_after_validation_is_rejected(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    review["items"][0]["human_review"]["ranks"] = ["2", "2"]
    _write_review(_review_path(out), review)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})

    result = _diag(tmp_path, out, rp, run_dir)
    assert result["summary"]["included_items"] == 0
    assert result["global_error_codes"] == ["validation_hash_mismatch"]
    assert any("哈希" in e for e in result["global_errors"])
    assert all(e["reason_code"] == "validation_hash_mismatch" for e in result["excluded"])


def test_invalid_validation_report_excludes_everything(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    _confirm(review["items"][0])
    review["items"][0]["human_review"]["identity_type"] = "model"
    _write_review(_review_path(out), review)
    report = _validate(tmp_path, _review_path(out), root, "校验输出")
    assert report["summary"]["validation_status"] == "invalid"
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})

    result = _diag(tmp_path, out, tmp_path / "校验输出" / "validation_report.json", run_dir)
    assert result["summary"]["included_items"] == 0
    assert result["global_errors"]
    assert result["evaluation_status"] == EVAL_STATUS_NOT_EVALUABLE


def test_existing_output_dir_is_not_overwritten(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _diag(tmp_path, out, rp, run_dir)
    with pytest.raises(FileExistsError):
        _diag(tmp_path, out, rp, run_dir)


def test_missing_input_files_report_global_errors(tmp_path):
    result = adapt_review(tmp_path / "无.json", tmp_path / "无报告.json", tmp_path / "无评估目录", tmp_path / "诊断输出")
    assert result["summary"]["included_items"] == 0
    assert len(result["global_errors"]) >= 2


def test_cli_exit_codes(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    ok = tmp_path / "cli_ok"
    assert main([str(_review_path(out)), str(rp), str(ok), "--evaluation-run-dir", str(run_dir)]) == 0
    assert main([str(_review_path(out)), str(rp), str(ok), "--evaluation-run-dir", str(run_dir)]) == 2
    assert main([str(tmp_path / "无.json"), str(rp), str(tmp_path / "cli_bad"), "--evaluation-run-dir", str(run_dir)]) == 1


def test_cli_requires_evaluation_run_dir(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    with pytest.raises(SystemExit):
        main([str(_review_path(out)), str(rp), str(tmp_path / "cli_no_run")])


def test_cli_not_evaluable_exit_zero(tmp_path):
    root, out, review, rp = _setup(tmp_path, confirm_first=False)
    run_dir = _make_eval_run(tmp_path, root, review)
    code = main([str(_review_path(out)), str(rp), str(tmp_path / "cli_ne"), "--evaluation-run-dir", str(run_dir)])
    assert code == 0


# ---------- 新增：预测来源与状态语义 ----------

def test_only_roi_predictions_are_used_not_machine_candidate(tmp_path):
    # machine_candidate 与 annotation glyphs 故意与 ROI prediction 不同
    root, out, review, rp = _setup(tmp_path)
    jia = next(i for i in review["items"] if i["image"]["filename"] == JIA)
    jia["machine_candidate"]["ranks"] = ["2", "2", "Q"]  # 完全不同的机器候选
    _write_review(_review_path(out), review)
    report = _validate(tmp_path, _review_path(out), root, "校验输出2")
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})

    result = _diag(tmp_path, out, tmp_path / "校验输出2" / "validation_report.json", run_dir)
    row = result["included"][0]
    assert row["predicted_multiset"] == {"大王": 1, "小王": 1, "A": 2, "K": 1, "10": 1}
    assert row["exact_match"] is True


def test_machine_candidate_correct_but_roi_empty_uses_roi(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    jia = next(i for i in review["items"] if i["image"]["filename"] == JIA)
    jia["machine_candidate"]["ranks"] = list(DEFAULT_RANKS)  # 机器候选完全正确
    _write_review(_review_path(out), review)
    report = _validate(tmp_path, _review_path(out), root, "校验输出2")
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: []})  # ROI 为空

    result = _diag(tmp_path, out, tmp_path / "校验输出2" / "validation_report.json", run_dir)
    row = result["included"][0]
    assert row["predicted_multiset"] == {}
    assert row["exact_match"] is False
    assert row["missing_from_prediction"] == {"大王": 1, "小王": 1, "A": 2, "K": 1, "10": 1}
    assert row["inference"]["detection_disposition"] == "successful_inference_zero_detections"


def test_zero_detections_not_treated_as_failure(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: []})
    result = _diag(tmp_path, out, rp, run_dir)

    row = result["included"][0]
    assert result["evaluation_status"] == EVAL_STATUS_DIAGNOSTIC
    assert row["inference"]["roi_status"] == "inference_ok"
    assert row["inference"]["run_ok"] is True
    assert row["inference"]["detection_disposition"] == "successful_inference_zero_detections"
    assert row["inference"]["results_count"] == 0
    dm = result["diagnostic_metrics"]
    assert dm["tp"] == 0 and dm["fp"] == 0
    assert dm["fn"] == 6
    assert dm["precision"] is None
    assert dm["recall"] == 0.0


def test_uncertain_and_invalid_records_excluded_with_stable_reason_code(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    yi = next(i for i in review["items"] if i["image"]["filename"] == YI)
    yi["human_review"].update({"review_status": "uncertain", "ranks": ["K"], "uncertainty": "截图模糊"})
    _write_review(_review_path(out), review)
    report = _validate(tmp_path, _review_path(out), root, "校验输出2")
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})

    result = _diag(tmp_path, out, tmp_path / "校验输出2" / "validation_report.json", run_dir)
    codes = {e["filename"]: e["reason_code"] for e in result["excluded"]}
    assert codes[YI] == "not_valid_confirmed"
    assert result["summary"]["included_items"] == 1


def test_image_sha_mismatch_excluded(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    jia = next(i for i in review["items"] if i["image"]["filename"] == JIA)
    img_path = root / jia["image"]["source_relative_path"]
    _write_image(img_path, (1, 2, 3))  # 同尺寸、不同内容
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})

    result = _diag(tmp_path, out, rp, run_dir)
    ex = {e["filename"]: e for e in result["excluded"]}
    assert ex[JIA]["reason_code"] == "image_sha_mismatch"
    assert result["summary"]["included_items"] == 0


def test_image_dimension_mismatch_excluded(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    jia = next(i for i in review["items"] if i["image"]["filename"] == JIA)
    jia["image"]["width"] = 999  # 记录尺寸错误，但哈希不变
    _write_review(_review_path(out), review)
    fake_rp = _write_fake_valid_report(_review_path(out), review,
                                       tmp_path / "fake_validation" / "validation_report.json",
                                       {jia["review_id"]})
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})

    result = adapt_review(_review_path(out), fake_rp, run_dir, tmp_path / "诊断输出")
    ex = {e["filename"]: e for e in result["excluded"]}
    assert ex[JIA]["reason_code"] == "image_dimension_mismatch"
    assert result["summary"]["included_items"] == 0


def test_roi_box_mismatch_excluded(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS},
                             roi_overrides={JIA: {"box": [1, 2, 3, 4]}})
    result = _diag(tmp_path, out, rp, run_dir)
    ex = {e["filename"]: e for e in result["excluded"]}
    assert ex[JIA]["reason_code"] == "roi_box_mismatch"
    assert result["summary"]["included_items"] == 0


@pytest.mark.parametrize("case,omit,failed,broken", [
    ("missing_roi", True, False, False),
    ("inference_failed", False, True, False),
    ("result_structure_broken", False, False, True),
])
def test_roi_missing_or_failed_or_broken_structure(tmp_path, case, omit, failed, broken):
    root, out, review, rp = _setup(tmp_path)
    kwargs = {"roi_preds": {JIA: DEFAULT_RANKS}}
    if omit:
        kwargs["omit_roi"] = {JIA}
    if failed:
        kwargs["roi_overrides"] = {JIA: {"status": "inference_failed", "ok": False}}
    if broken:
        kwargs["roi_overrides"] = {JIA: {"run_result": {"width": 1, "height": 1}}}
    run_dir = _make_eval_run(tmp_path, root, review, **kwargs)
    result = _diag(tmp_path, out, rp, run_dir)
    ex = {e["filename"]: e for e in result["excluded"]}
    if omit:
        assert ex[JIA]["reason_code"] == "roi_binding_missing"
    elif failed:
        assert ex[JIA]["reason_code"] == "roi_inference_failed"
    elif broken:
        assert ex[JIA]["reason_code"] == "roi_result_structure_invalid"
    assert result["summary"]["included_items"] == 0


def test_duplicate_review_id_rejected(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    jia = next(i for i in review["items"] if i["image"]["filename"] == JIA)
    dup = copy.deepcopy(jia)  # 同一 review_id
    review["items"].append(dup)
    _write_review(_review_path(out), review)
    fake_rp = _write_fake_valid_report(_review_path(out), review,
                                       tmp_path / "fake_validation" / "validation_report.json",
                                       {jia["review_id"]})
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    result = adapt_review(_review_path(out), fake_rp, run_dir, tmp_path / "诊断输出")
    codes = [c for e in result["excluded"] for c in e["reason_codes"]]
    assert "duplicate_validation_review_id" in result["global_error_codes"]
    assert result["summary"]["included_items"] == 0


def test_duplicate_review_filename_and_multi_bound_rejected(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    jia = next(i for i in review["items"] if i["image"]["filename"] == JIA)
    dup = copy.deepcopy(jia)
    dup["review_id"] = jia["review_id"] + "-dup"
    review["items"].append(dup)
    _write_review(_review_path(out), review)
    fake_rp = _write_fake_valid_report(_review_path(out), review,
                                       tmp_path / "fake_validation" / "validation_report.json",
                                       {jia["review_id"], dup["review_id"]})
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    result = adapt_review(_review_path(out), fake_rp, run_dir, tmp_path / "诊断输出")
    codes = [c for e in result["excluded"] for c in e["reason_codes"]]
    assert "duplicate_validation_filename" in result["global_error_codes"]
    assert "duplicate_validation_image" in result["global_error_codes"]
    assert result["summary"]["included_items"] == 0


def test_duplicate_manifest_filename_rejected(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    jia = next(i for i in review["items"] if i["image"]["filename"] == JIA)
    extra = {"filename": JIA, "path": str(root / jia["image"]["source_relative_path"]),
             "sha256": jia["image"]["sha256"], "width": jia["image"]["width"],
             "height": jia["image"]["height"], "decodable": True, "format": ".jpg", "input_errors": []}
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS}, manifest_extra=[extra])
    result = _diag(tmp_path, out, rp, run_dir)
    ex = {e["filename"]: e for e in result["excluded"]}
    assert ex[JIA]["reason_code"] == "duplicate_manifest_filename"
    assert result["summary"]["included_items"] == 0


def test_duplicate_roi_filename_rejected(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    # 读取既有 roi_diagnostic 第一条再复制
    preds = json.loads((run_dir / "predictions.json").read_text(encoding="utf-8"))
    first = next(r for r in preds["roi_diagnostic"] if r["filename"] == JIA)
    preds["roi_diagnostic"].append(copy.deepcopy(first))
    (run_dir / "predictions.json").write_text(json.dumps(preds, ensure_ascii=False, indent=2), encoding="utf-8")

    result = _diag(tmp_path, out, rp, run_dir)
    ex = {e["filename"]: e for e in result["excluded"]}
    assert ex[JIA]["reason_code"] == "duplicate_roi_filename"
    assert result["summary"]["included_items"] == 0


def test_non_hand_scope_content_excluded(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    jia = next(i for i in review["items"] if i["image"]["filename"] == JIA)
    jia["human_review"]["content"] = "full_image"  # 非 rank_multiset
    _write_review(_review_path(out), review)
    fake_rp = _write_fake_valid_report(_review_path(out), review,
                                       tmp_path / "fake_validation" / "validation_report.json",
                                       {jia["review_id"]})
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    result = adapt_review(_review_path(out), fake_rp, run_dir, tmp_path / "诊断输出")
    ex = {e["filename"]: e for e in result["excluded"]}
    assert ex[JIA]["reason_code"] == "scope_content_mismatch"
    assert result["summary"]["included_items"] == 0


def test_zero_denominator_ratios_null(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: []})
    result = _diag(tmp_path, out, rp, run_dir)
    dm = result["diagnostic_metrics"]
    assert dm["tp"] == 0 and dm["fp"] == 0
    assert dm["precision"] is None  # 0 / 0 分母为零 → null
    assert dm["recall"] == 0.0
    assert dm["f1"] == 0.0


def test_all_input_files_hash_unchanged(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    before = {str(p): _sha(p) for p in _all_input_paths(root, out, rp, run_dir)}
    _diag(tmp_path, out, rp, run_dir)
    after = {str(p): _sha(p) for p in _all_input_paths(root, out, rp, run_dir)}
    assert before == after


def test_output_contains_evidence_and_declarations(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    result = _diag(tmp_path, out, rp, run_dir)

    assert result["report_kind"] == REPORT_KIND
    assert result["inputs"]["review_json"]["sha256"] == _sha(_review_path(out))
    assert result["inputs"]["validation_report"]["sha256"] == _sha(rp)
    for name in ("predictions.json", "image_manifest.json", "evaluation_protocol.json",
                 "evaluation_status.json", "source_integrity_before.json", "source_integrity_after.json"):
        assert result["inputs"]["evaluation_files"][name]["sha256"] == _sha(run_dir / name)
    assert len(result["inputs"]["source_images"]) == 2
    assert result["boundary_declarations"]
    assert all("reason_code" in e for e in result["excluded"])


def test_evaluation_not_completed_blocked(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS},
                             status={"status": "running"})
    result = _diag(tmp_path, out, rp, run_dir)
    assert result["global_error_codes"] == ["evaluation_not_completed"]
    assert result["summary"]["included_items"] == 0
    assert result["evaluation_status"] == EVAL_STATUS_NOT_EVALUABLE


# ---------- 新增：代码溯源与原子性 ----------

def test_eval_script_hash_mismatch_limitation(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS},
                             eval_script_hash="0" * 64)
    result = _diag(tmp_path, out, rp, run_dir)
    cp = result["code_provenance"]
    assert cp["evaluation_script_matches"] is False
    assert result["summary"]["included_items"] == 1  # 仍允许生成诊断
    assert any("evaluation_script" in lim for lim in cp["limitations"])


def test_recognition_hash_mismatch_provenance(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS},
                             recognition_hashes={"vision/__init__.py": "0" * 64})
    result = _diag(tmp_path, out, rp, run_dir)
    cp = result["code_provenance"]
    assert cp["recognition_source_current_match"] is False
    assert "vision/__init__.py" in cp["recognition_provenance_mismatches"]
    assert any("provenance mismatch" in lim or "不能默认为同一识别代码版本" in lim for lim in cp["limitations"])


def test_input_change_during_write_no_success_report(tmp_path, monkeypatch):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    out_dir = tmp_path / "诊断输出"
    monkeypatch.setattr(adapter, "_check_inputs_unchanged", lambda before: [str(_review_path(out))])
    with pytest.raises(_IntegrityError):
        adapt_review(_review_path(out), rp, run_dir, out_dir)
    assert not out_dir.exists()
    leftovers = [p for p in out_dir.parent.iterdir() if p.name.startswith(out_dir.name + ".tmp-")]
    assert leftovers == []


def test_existing_output_dir_contents_unchanged(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    out_dir = tmp_path / "诊断输出"
    out_dir.mkdir()
    known = out_dir / "known.bin"
    known.write_bytes(b"do-not-change")
    with pytest.raises(FileExistsError):
        adapt_review(_review_path(out), rp, run_dir, out_dir)
    assert known.read_bytes() == b"do-not-change"
    assert sorted(p.name for p in out_dir.iterdir()) == ["known.bin"]


# ---------- 验收回归：报告唯一性、完整性声明、ROI 来源及 F1 ----------

def _rewrite_json(path, change):
    data = json.loads(path.read_text(encoding="utf-8"))
    change(data)
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")


def _blocked_by(tmp_path, root, out, rp, run_dir, code):
    result = _diag(tmp_path, out, rp, run_dir)
    assert code in result["global_error_codes"]
    assert result["summary"]["included_items"] == 0
    assert main([str(_review_path(out)), str(rp), str(tmp_path / "cli_blocked"),
                 "--evaluation-run-dir", str(run_dir)]) == 1
    return result


def test_validation_duplicate_effective_confirmation_never_double_counts(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _rewrite_json(rp, lambda report: report["items"].append(copy.deepcopy(
        next(i for i in report["items"] if i["record_status"] == "valid_confirmed"))))
    result = _blocked_by(tmp_path, root, out, rp, run_dir, "duplicate_validation_review_id")
    assert result["diagnostic_metrics"] is None
    assert result["summary"]["exact_match_items"] == 0


def test_validation_duplicate_review_id_even_if_second_record_unreviewed_is_rejected(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    def duplicate(report):
        report["items"][1]["review_id"] = report["items"][0]["review_id"]
    _rewrite_json(rp, duplicate)
    _blocked_by(tmp_path, root, out, rp, run_dir, "duplicate_validation_review_id")


def test_validation_duplicate_filename_with_different_ids_is_rejected(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _rewrite_json(rp, lambda report: report["items"][1].update(filename=report["items"][0]["filename"]))
    _blocked_by(tmp_path, root, out, rp, run_dir, "duplicate_validation_filename")


def test_validation_filename_must_match_review_filename(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _rewrite_json(rp, lambda report: report["items"][0].update(filename="伪造.jpg"))
    _blocked_by(tmp_path, root, out, rp, run_dir, "validation_filename_mismatch")


@pytest.mark.parametrize("key,value", [
    ("total_items", 99), ("effective_confirmations", 0), ("unreviewed", 0),
    ("uncertain", 1), ("invalid_items", 1), ("validation_status", "invalid"),
    ("completion_status", "complete"),
])
def test_validation_summary_disagrees_with_items_is_rejected(tmp_path, key, value):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _rewrite_json(rp, lambda report: report["summary"].update({key: value}))
    _blocked_by(tmp_path, root, out, rp, run_dir, "validation_summary_mismatch")


@pytest.mark.parametrize("change,code", [
    (lambda after: after.update(integrity_status="changed", unchanged=False,
                                changes={"changed": True, "modified": ["image.jpg"]}), "source_integrity_changed"),
    (lambda after: after.update(errors=[{"path": "image.jpg", "error": "read failed"}]), "source_integrity_errors"),
    (lambda after: after.update(integrity={"verified": False, "unchanged": True}), "source_integrity_mismatch"),
    (lambda after: after.update(changes={"changed": True}), "source_integrity_changed"),
])
def test_source_integrity_after_bad_declaration_blocks(tmp_path, change, code):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _rewrite_json(run_dir / "source_integrity_after.json", change)
    _blocked_by(tmp_path, root, out, rp, run_dir, code)


def test_source_integrity_before_errors_block(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _rewrite_json(run_dir / "source_integrity_before.json", lambda before: before.update(errors=["scan failed"]))
    _blocked_by(tmp_path, root, out, rp, run_dir, "source_integrity_errors")


def test_source_integrity_root_mismatch_blocks(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _rewrite_json(run_dir / "source_integrity_after.json", lambda after: after.update(root="other-root"))
    _blocked_by(tmp_path, root, out, rp, run_dir, "source_integrity_root_mismatch")


def test_evaluation_status_conflicts_with_after_integrity_blocks(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS},
                             status={"integrity_after_error_count": 2})
    _blocked_by(tmp_path, root, out, rp, run_dir, "evaluation_integrity_mismatch")


@pytest.mark.parametrize("field,value", [("source", "regions.table"), ("source", None),
                                          ("region_name", "table")])
def test_non_hand_roi_scope_excluded_even_when_box_matches(tmp_path, field, value):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    def alter(preds):
        row = next(r for r in preds["roi_diagnostic"] if r["filename"] == JIA)
        if field == "source":
            if value is None:
                row["region"].pop("source")
            else:
                row["region"]["source"] = value
        else:
            row["region_name"] = value
    _rewrite_json(run_dir / "predictions.json", alter)
    result = _diag(tmp_path, out, rp, run_dir)
    assert result["summary"]["included_items"] == 0
    assert next(e for e in result["excluded"] if e["filename"] == JIA)["reason_code"] == "roi_scope_mismatch"


def test_non_hand_protocol_roi_source_blocks_globally(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _rewrite_json(run_dir / "evaluation_protocol.json",
                  lambda protocol: protocol["roi_rule"].update(source="regions.table"))
    _blocked_by(tmp_path, root, out, rp, run_dir, "roi_scope_mismatch")


def test_all_missing_cards_f1_is_zero(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: []})
    result = _diag(tmp_path, out, rp, run_dir)
    assert (result["diagnostic_metrics"]["tp"], result["diagnostic_metrics"]["fp"],
            result["diagnostic_metrics"]["fn"], result["diagnostic_metrics"]["f1"]) == (0, 0, 6, 0.0)


def test_zero_tp_fp_fn_f1_is_null():
    # 真实人工确认不允许空手牌；仅在计分函数边界验证数学零分母。
    metric = adapter._diagnostic_metrics([{"matched_card_count": 0, "extra_in_prediction": {},
                                          "missing_from_prediction": {}}])
    assert (metric["tp"], metric["fp"], metric["fn"]) == (0, 0, 0)
    assert metric["f1"] is None


def test_validation_same_image_sha_confirmed_under_different_filenames_blocks(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    jia = next(i for i in review["items"] if i["image"]["filename"] == JIA)
    yi = next(i for i in review["items"] if i["image"]["filename"] == YI)
    _confirm(yi)
    yi["image"]["sha256"] = jia["image"]["sha256"]
    _write_review(_review_path(out), review)
    fake_rp = _write_fake_valid_report(_review_path(out), review,
                                       tmp_path / "fake_validation" / "validation_report.json",
                                       {jia["review_id"], yi["review_id"]})
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _blocked_by(tmp_path, root, out, fake_rp, run_dir, "duplicate_validation_image")


@pytest.mark.parametrize("change", [
    lambda after: after["files"].update({"file.jpg": "new-hash"}),
    lambda after: after["changes"].update(added=["file.jpg"]),
])
def test_integrity_diff_cannot_claim_unchanged_with_changes(tmp_path, change):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _rewrite_json(run_dir / "source_integrity_after.json", change)
    _blocked_by(tmp_path, root, out, rp, run_dir, "source_integrity_mismatch")


def test_validation_status_and_confirmation_flag_must_agree(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    def inconsistent(report):
        item = next(i for i in report["items"] if i["record_status"] == "valid_confirmed")
        item["confirmation_valid"] = False
        report["summary"]["effective_confirmations"] = 0
        report["summary"]["completion_status"] = "incomplete"
    _rewrite_json(rp, inconsistent)
    _blocked_by(tmp_path, root, out, rp, run_dir, "validation_summary_mismatch")


@pytest.mark.parametrize("name,code", [
    ("source_integrity_before.json", "source_integrity_schema_invalid"),
    ("source_integrity_after.json", "source_integrity_schema_invalid"),
    ("evaluation_status.json", "evaluation_integrity_mismatch"),
])
def test_null_integrity_input_never_passes_as_verified(tmp_path, name, code):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    (run_dir / name).write_text("null", encoding="utf-8")
    _blocked_by(tmp_path, root, out, rp, run_dir, code)


@pytest.mark.parametrize("name_value", ["hand", None])
def test_top_level_hand_region_name_or_missing_is_included(tmp_path, name_value):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})

    def change(preds):
        row = next(r for r in preds["roi_diagnostic"] if r["filename"] == JIA)
        if name_value is not None:
            row["region_name"] = name_value

    _rewrite_json(run_dir / "predictions.json", change)
    result = _diag(tmp_path, out, rp, run_dir)
    assert result["global_errors"] == []
    assert result["summary"]["included_items"] == 1
    assert result["included"][0]["filename"] == JIA


@pytest.mark.parametrize("name_value", [None, 0, False, {}, ["hand"]])
def test_non_string_top_level_region_name_is_excluded(tmp_path, name_value):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})

    def change(preds):
        row = next(r for r in preds["roi_diagnostic"] if r["filename"] == JIA)
        row["region_name"] = name_value

    _rewrite_json(run_dir / "predictions.json", change)
    result = _diag(tmp_path, out, rp, run_dir)
    assert result["summary"]["included_items"] == 0
    assert next(e for e in result["excluded"] if e["filename"] == JIA)["reason_code"] == "roi_scope_mismatch"


@pytest.mark.parametrize("top_level,nested,want_included", [
    ("table", "hand", 0),
    ("hand", "table", 1),
    (None, "table", 1),
    (None, "hand", 1),
])
def test_nested_region_name_does_not_override_top_level_or_missing(tmp_path, top_level, nested, want_included):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})

    def change(preds):
        row = next(r for r in preds["roi_diagnostic"] if r["filename"] == JIA)
        row["region"]["region_name"] = nested
        if top_level is not None:
            row["region_name"] = top_level

    _rewrite_json(run_dir / "predictions.json", change)
    result = _diag(tmp_path, out, rp, run_dir)
    assert result["summary"]["included_items"] == want_included
    if not want_included:
        assert next(e for e in result["excluded"] if e["filename"] == JIA)["reason_code"] == "roi_scope_mismatch"


def test_roi_region_must_be_object(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})

    def change(preds):
        next(r for r in preds["roi_diagnostic"] if r["filename"] == JIA)["region"] = [1, 2, 3, 4]

    _rewrite_json(run_dir / "predictions.json", change)
    result = _diag(tmp_path, out, rp, run_dir)
    assert result["summary"]["included_items"] == 0
    assert next(e for e in result["excluded"] if e["filename"] == JIA)["reason_code"] == "roi_scope_mismatch"


def test_source_integrity_before_count_disagrees_with_files_blocks(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _rewrite_json(run_dir / "source_integrity_before.json", lambda doc: doc.update(count=1))
    _blocked_by(tmp_path, root, out, rp, run_dir, "source_integrity_mismatch")


def test_source_integrity_after_count_disagrees_with_files_blocks(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _rewrite_json(run_dir / "source_integrity_after.json", lambda doc: doc.update(count=1))
    _blocked_by(tmp_path, root, out, rp, run_dir, "source_integrity_mismatch")


def test_source_integrity_before_after_counts_disagree_with_same_files_blocks(tmp_path):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    files = {"a.jpg": "same-hash"}
    _rewrite_json(run_dir / "source_integrity_before.json", lambda doc: doc.update(files=files, count=1))
    _rewrite_json(run_dir / "source_integrity_after.json", lambda doc: doc.update(files=files, count=2))
    _blocked_by(tmp_path, root, out, rp, run_dir, "source_integrity_mismatch")


@pytest.mark.parametrize("filename,value", [
    ("source_integrity_before.json", -1),
    ("source_integrity_after.json", -1),
    ("source_integrity_before.json", True),
    ("source_integrity_after.json", 0.0),
])
def test_source_integrity_count_requires_nonnegative_integer(tmp_path, filename, value):
    root, out, review, rp = _setup(tmp_path)
    run_dir = _make_eval_run(tmp_path, root, review, roi_preds={JIA: DEFAULT_RANKS})
    _rewrite_json(run_dir / filename, lambda doc: doc.update(count=value))
    _blocked_by(tmp_path, root, out, rp, run_dir, "source_integrity_mismatch")
