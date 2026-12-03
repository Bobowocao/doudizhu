"""真实截图评估工具测试：只验证评估代码本身。

本文件不把真实识别效果作为“必须达标”的断言，只验证指标计算、
真值资格判定、异常保留、JSON 序列化与命令行输出目录隔离。
"""
import hashlib
import json
import math
import os
import subprocess
import sys
from pathlib import Path

import cv2
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pytest

from tools.evaluate_real_baseline import (
    assess_eligibility,
    build_metrics,
    compute_multiset_metrics,
    count_results_by_status,
    has_formal_truth,
    is_dimension_consistent,
    is_hash_consistent,
    match_boxes_one_to_one,
    multiset_counts,
    normalize_rank,
    run_one,
    sanitize_for_json,
    summarize_results,
)


PROJECT_ROOT = Path(__file__).resolve().parents[1]


# ---- 合成夹具（不依赖真实识别效果） ----

def _write_jpeg(path: Path, width: int = 64, height: int = 32) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    img = np.full((height, width, 3), 255, dtype=np.uint8)
    ok, buf = cv2.imencode(".jpg", img)
    assert ok
    path.write_bytes(buf.tobytes())


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _make_project(tmp_path: Path, specs: list[dict], name: str = "fixture_project") -> Path:
    """建一个最小工程根：raw 图片 + annotations + config。"""
    root = tmp_path / name
    raw = root / "dataset" / "raw"
    ann_dir = root / "dataset" / "annotations"
    raw.mkdir(parents=True)
    ann_dir.mkdir(parents=True)
    for spec in specs:
        filename = spec["filename"]
        image_path = raw / filename
        if not spec.get("missing_image"):
            _write_jpeg(image_path, spec.get("pixel_width", 64), spec.get("pixel_height", 32))
        if spec.get("annotation", True) is False:
            continue
        ann = dict(spec.get("annotation") or {})
        if image_path.exists():
            ann.setdefault("sha256", _sha256(image_path))
        ann.setdefault("filename", filename)
        ann.setdefault("width", spec.get("pixel_width", 64))
        ann.setdefault("height", spec.get("pixel_height", 32))
        ann.setdefault("screenshot_id", Path(filename).stem)
        ann.setdefault("game_id", spec.get("game_id", "fixture-game"))
        ann.setdefault("holding_id", spec.get("holding_id", "fixture-holding"))
        ann.setdefault("annotation_version", "fixture-annotation-v1")
        ann.setdefault("glyphs", [{"rank": "A"}, {"rank": "K"}])
        ann.setdefault("regions", {"hand": [0, 0, 16, 16]})
        ann.setdefault("notes", "合成机器候选标注，仅用于评估工具测试")
        ann_dir.joinpath(Path(filename).stem + ".json").write_text(
            json.dumps(ann, ensure_ascii=False, indent=2), encoding="utf-8"
        )
    (root / "config.json").write_text(
        '{"confidence":{"auto_confirm":0.9,"review":0.7}}', encoding="utf-8"
    )
    return root


class _PipelineStub:
    def __init__(self, results=None, boxes_found=None, boxes_dropped=0, dropped=None):
        self._data = {
            "image_path": "",
            "width": 16,
            "height": 16,
            "resolution": [16, 16],
            "boxes_found": len(results or []) if boxes_found is None else boxes_found,
            "boxes_dropped": boxes_dropped,
            "results": list(results or []),
            "debug": [],
            "dropped_candidates": list(dropped or []),
        }

    def to_dict(self):
        return json.loads(json.dumps(self._data))


def _fake_recognize(results=None):
    def recognize(_path):
        return _PipelineStub(results)
    return recognize


def _read_json(path: Path):
    return json.loads(path.read_text(encoding="utf-8"))


# ---- 点数映射与多重集 ----

def test_normalize_rank_mapping():
    assert normalize_rank("大王") == "大王"
    assert normalize_rank("大") == "大王"
    assert normalize_rank("BJ") == "大王"
    assert normalize_rank("小王") == "小王"
    assert normalize_rank("SJ") == "小王"
    assert normalize_rank("A") == "A"
    assert normalize_rank("10") == "10"
    assert normalize_rank("XX") is None
    assert normalize_rank(None) is None


def test_duplicate_ranks_counted_by_count():
    assert multiset_counts(["A", "A", "K", "K", "K", "10"]) == {"A": 2, "K": 3, "10": 1}


def test_jokers_not_merged():
    assert multiset_counts(["大王", "小王"]) == {"大王": 1, "小王": 1}
    assert multiset_counts(["大", "小"]) == {"大王": 1, "小王": 1}


# ---- 多重集指标 ----

def test_completely_correct():
    m = compute_multiset_metrics({"A": 2, "K": 1}, {"A": 2, "K": 1})
    assert m["tp"] == 3 and m["fp"] == 0 and m["fn"] == 0
    assert m["precision"] == 1.0 and m["recall"] == 1.0 and m["f1"] == 1.0
    assert m["complete"] is True


def test_all_missed():
    m = compute_multiset_metrics({"A": 2, "K": 1}, {})
    assert m["tp"] == 0 and m["fp"] == 0 and m["fn"] == 3
    assert m["precision"] is None  # 零分母
    assert m["recall"] == 0.0 and m["f1"] == 0.0
    assert m["complete"] is False


def test_extra_predictions_with_no_truth():
    m = compute_multiset_metrics({}, {"A": 1})
    assert m["tp"] == 0 and m["fp"] == 1 and m["fn"] == 0
    assert m["precision"] == 0.0
    assert m["recall"] is None  # 零分母
    assert m["f1"] == 0.0


def test_prompt_example():
    # 真值 A,A,K；预测 A,K,Q -> TP=2 FP=1 FN=1 P=R=F1=2/3
    m = compute_multiset_metrics({"A": 2, "K": 1}, {"A": 1, "K": 1, "Q": 1})
    assert m["tp"] == 2 and m["fp"] == 1 and m["fn"] == 1
    assert abs(m["precision"] - 2 / 3) < 1e-12
    assert abs(m["recall"] - 2 / 3) < 1e-12
    assert abs(m["f1"] - 2 / 3) < 1e-12
    assert m["complete"] is False


# ---- 状态分离 ----

def test_status_split_review_failed_vs_confirmed():
    result = {
        "results": [
            {"rank": "A", "status": "CONFIRMED"},
            {"rank": "K", "status": "REVIEW"},
            {"rank": "Q", "status": "FAILED"},
            {"rank": "J", "status": "CONFIRMED"},
        ]
    }
    c = count_results_by_status(result)
    assert c == {"CONFIRMED": 2, "REVIEW": 1, "FAILED": 1}


# ---- 异常保留在运行清单 ----

def test_inference_exception_kept_in_run_record():
    def boom(path):
        raise RuntimeError("decode failed")

    rec = run_one("x.jpg", boom)
    assert rec["ok"] is False
    assert "RuntimeError" in rec["exception"]
    assert rec["result"] is None
    assert rec["elapsed_seconds"] is not None


# ---- 真值资格 ----

def test_hash_and_dimension_mismatch_rejects_formal():
    assert is_hash_consistent("abc", "abc") is True
    assert is_hash_consistent("abc", "def") is False
    assert is_dimension_consistent(100, 50, 100, 50) is True
    assert is_dimension_consistent(100, 50, 99, 50) is False
    assert is_dimension_consistent(None, 50, 100, 50) is False
    assert is_dimension_consistent("bad", 50, 100, 50) is False

    meta = {
        "sha256_consistent": False,
        "dimension_consistent": True,
        "has_human_confirmation": True,
        "has_rank_list": True,
        "has_full_coverage": True,
        "has_review_or_uncertain": False,
    }
    assert assess_eligibility(meta)["level"] != "formal_truth"


def test_no_fake_accuracy_without_valid_truth():
    eligibilities = [
        {"level": "machine_reference"},
        {"level": "manual_review_required"},
    ]
    assert has_formal_truth(eligibilities) is False


def test_partial_annotation_not_whole_image_truth():
    meta = {
        "sha256_consistent": True,
        "dimension_consistent": True,
        "has_human_confirmation": True,
        "has_rank_list": True,
        "has_full_coverage": False,  # 只覆盖手牌区
        "has_review_or_uncertain": False,
        "coverage": {"declared_regions": ["hand"], "full_image": False},
        "confirmed_regions": ["hand"],
        "evaluation_regions": ["hand"],
    }
    e = assess_eligibility(meta)
    assert e["level"] == "formal_partial"
    assert e["level"] != "formal_truth"
    assert e["eligible_for_whole_image_formal_score"] is False
    assert has_formal_truth([e]) is False


def test_unresolved_dispute_blocks_formal_truth():
    meta = {
        "sha256_consistent": True,
        "dimension_consistent": True,
        "has_human_confirmation": True,
        "has_rank_list": True,
        "has_full_coverage": True,
        "has_review_or_uncertain": False,
        "unresolved_disputes": [{"id": "d-1", "status": "open", "field": "rank"}],
    }
    e = assess_eligibility(meta)
    assert e["level"] == "manual_review_required"
    assert e["eligible_for_whole_image_formal_score"] is False
    assert any("争议" in r for r in e["reasons"])


def test_explicit_human_confirmation_and_dispute_build_evidence(tmp_path):
    from tools.evaluate_real_baseline import build_eligibility, build_manifest

    root = _make_project(tmp_path, [
        {
            "filename": "human.jpg",
            "annotation": {
                "human_confirmation": {
                    "confirmed": True,
                    "confirmed_by": "fixture-human",
                    "reviewer_type": "human",
                    "record_id": "human-1",
                    "scope": "full_image",
                },
                "coverage": {"full_image": True},
                "unresolved_disputes": [
                    {"id": "dispute-1", "status": "open", "field": "rank"}
                ],
            },
        },
        {"filename": "name_only_corrected_reviewed.jpg", "annotation": {}},
    ])
    manifest = build_manifest(root, sorted((root / "dataset" / "raw").glob("*.jpg")))
    eligibility = {e["filename"]: e for e in build_eligibility(manifest)}

    disputed = eligibility["human.jpg"]
    assert disputed["human_confirmation"]["found"] is True
    assert disputed["unresolved_dispute_status"] == "存在未解决争议"
    assert disputed["level"] != "formal_truth"

    # corrected/reviewed 仅出现在文件名中，不能当作人工确认依据。
    name_only = eligibility["name_only_corrected_reviewed.jpg"]
    assert name_only["human_confirmation"]["found"] is False
    assert name_only["level"] != "formal_truth"


# ---- 空间匹配（确定性一对一） ----

def test_spatial_match_one_to_one_deterministic():
    pred = [[0, 0, 10, 10], [20, 0, 10, 10]]
    truth = [[1, 1, 10, 10], [21, 1, 10, 10]]
    m1 = match_boxes_one_to_one(pred, truth, iou_threshold=0.5)
    m2 = match_boxes_one_to_one(pred, truth, iou_threshold=0.5)
    assert m1 == m2  # 确定性
    matched_pred = {p for p, _, _ in m1}
    matched_truth = {t for _, t, _ in m1}
    assert len(matched_pred) == len(m1) and len(matched_truth) == len(m1)  # 一对一


# ---- NaN/Inf 序列化 ----

def test_nan_inf_sanitized_and_json_readable():
    data = {"a": float("nan"), "b": float("inf"), "c": -float("inf"), "d": 1.5}
    sanitized = sanitize_for_json(data)
    assert sanitized["a"] == "NaN"
    assert sanitized["b"] == "Infinity"
    assert sanitized["c"] == "-Infinity"
    assert sanitized["d"] == 1.5
    text = json.dumps(sanitized)
    assert json.loads(text) == sanitized


# ---- 汇总与命令行输出目录隔离 ----

def test_summarize_results_counts():
    runs = [
        {"ok": True, "result": {"results": [{"status": "CONFIRMED"}, {"status": "REVIEW"}], "boxes_dropped": 1}},
        {"ok": False, "exception": "boom"},
    ]
    s = summarize_results(runs)
    assert s["total"] == 2
    assert s["ok"] == 1 and s["failed"] == 1
    assert s["confirmed"] == 1 and s["review"] == 1 and s["failed_status"] == 0
    assert s["dropped"] == 1


def test_cli_output_dir_isolation(tmp_path):
    from tools.evaluate_real_baseline import main
    from vision.recognition_pipeline import PipelineResult

    out_dir = tmp_path / "eval_out"
    img = PROJECT_ROOT / "dataset" / "raw" / "photo_2.jpg"

    def fake_recognize(path):
        return PipelineResult(results=[], boxes_found=0, boxes_dropped=0, debug=[])

    code = main(str(out_dir), images=[str(img)], recognize_fn=fake_recognize)

    assert code == 0
    assert (out_dir / "image_manifest.json").exists()
    assert (out_dir / "predictions.json").exists()
    assert (out_dir / "summary_metrics.json").exists()
    assert (out_dir / "REAL_RECOGNITION_BASELINE_REPORT.md").exists()


# ---- 真实 CLI（模块入口 + 子进程） ----

def _cli_env():
    env = os.environ.copy()
    env.pop("PYTHONPATH", None)
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    env["QT_QPA_PLATFORM"] = "offscreen"
    return env


def test_true_cli_subprocess_writes_protocol_and_report(tmp_path):
    root = _make_project(tmp_path, [{"filename": "one.jpg"}])
    out = tmp_path / "cli_out"
    proc = subprocess.run(
        [
            sys.executable,
            "-B",
            "-m",
            "tools.evaluate_real_baseline",
            str(out),
            "--project-root",
            str(root),
        ],
        cwd=str(PROJECT_ROOT),
        env=_cli_env(),
        capture_output=True,
        text=True,
        timeout=120,
    )
    assert proc.returncode == 0, proc.stderr
    assert "evaluation_status=completed" in proc.stdout
    assert "Traceback" not in proc.stderr
    assert (out / "evaluation_protocol.json").exists()
    assert (out / "predictions.json").exists()
    assert (out / "REAL_RECOGNITION_BASELINE_REPORT.md").exists()
    protocol = _read_json(out / "evaluation_protocol.json")
    assert protocol["entrypoint"]["module"] == "tools.evaluate_real_baseline"
    assert protocol["input"]["images"][0]["filename"] == "one.jpg"
    assert protocol["input"]["images"][0]["sha256"]


def test_true_cli_rejects_existing_output_without_touching_it(tmp_path):
    root = _make_project(tmp_path, [{"filename": "one.jpg"}])
    out = tmp_path / "existing_out"
    out.mkdir()
    known = out / "known.bin"
    known.write_bytes(b"must-not-change\x00\xff")
    before_names = sorted(p.name for p in out.iterdir())
    before_bytes = known.read_bytes()

    proc = subprocess.run(
        [
            sys.executable,
            "-B",
            "-m",
            "tools.evaluate_real_baseline",
            str(out),
            "--project-root",
            str(root),
        ],
        cwd=str(PROJECT_ROOT),
        env=_cli_env(),
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert proc.returncode != 0
    assert "already exists" in proc.stderr.lower() or "已存在" in proc.stderr
    assert sorted(p.name for p in out.iterdir()) == before_names
    assert known.read_bytes() == before_bytes


# ---- 动态报告 / 输入异常 / ROI / 协议 / 完整性 / 正式评分 ----

def test_single_image_report_has_actual_counts_and_unknowns(tmp_path):
    from tools.evaluate_real_baseline import main

    root = _make_project(tmp_path, [
        {"filename": "only.jpg", "game_id": None, "holding_id": None}
    ])
    out = tmp_path / "single_out"
    code = main(str(out), project_root=root, recognize_fn=_fake_recognize())
    assert code == 0

    manifest = _read_json(out / "image_manifest.json")
    summary = _read_json(out / "summary_metrics.json")
    report = (out / "REAL_RECOGNITION_BASELINE_REPORT.md").read_text(encoding="utf-8")
    assert len(manifest["images"]) == 1
    assert summary["run_summary_full_image"]["total"] == 1
    assert "截图总数：1" in report
    assert "未知牌局（game_id）：1" in report
    assert "未知持牌状态（holding_id）：1" in report
    assert "截图总数：10" not in report
    assert "1179x544" not in report

    invocation = _read_json(out / "invocation.json")
    assert invocation["exit_code"] is None
    assert invocation["exit_code_recorded_by"] == "external caller"
    assert not (out / "commands-and-exit-codes.json").exists()


def test_missing_annotation_bad_dimensions_bad_rank_are_recorded(tmp_path):
    from tools.evaluate_real_baseline import main

    root = _make_project(tmp_path, [
        {"filename": "bad_rank.jpg", "annotation": {"glyphs": [{"rank": "XX"}, {"rank": "A"}]}},
        {"filename": "missing_ann.jpg", "annotation": False},
        {"filename": "bad_dims.jpg", "annotation": {"width": "bad", "height": None}},
    ])
    out = tmp_path / "bad_inputs_out"
    code = main(str(out), project_root=root, recognize_fn=_fake_recognize())
    assert code == 0

    manifest = {im["filename"]: im for im in _read_json(out / "image_manifest.json")["images"]}
    assert manifest["missing_ann.jpg"]["annotation_error"]
    assert manifest["bad_dims.jpg"]["dimension_match"] is False
    assert manifest["bad_dims.jpg"]["dimension_reason"]
    assert manifest["bad_rank.jpg"]["hand_ranks_raw"] == ["XX", "A"]
    assert manifest["bad_rank.jpg"]["invalid_ranks"][0]["raw"] == "XX"
    assert manifest["bad_rank.jpg"]["invalid_ranks"][0]["reason"]

    eligibility = {e["filename"]: e for e in _read_json(out / "annotation_eligibility.json")}
    for name in ("bad_rank.jpg", "missing_ann.jpg", "bad_dims.jpg"):
        assert eligibility[name]["level"] != "formal_truth"
        assert eligibility[name]["eligible_for_whole_image_formal_score"] is False

    summary_text = (out / "summary_metrics.json").read_text(encoding="utf-8")
    formal = _read_json(out / "summary_metrics.json")["formal"]
    assert formal["status"] == "not_implemented"
    assert formal["tool_capability"] == "not_implemented"
    assert formal["metrics"] is None
    assert '"status": "computed"' not in summary_text


def test_missing_and_invalid_roi_keep_reason_and_do_not_block_other_images(tmp_path):
    from tools.evaluate_real_baseline import main

    root = _make_project(tmp_path, [
        {"filename": "no_roi.jpg", "annotation": {"regions": {}}},
        {"filename": "bad_roi.jpg", "annotation": {"regions": {"hand": [-1, 0, 10, 10]}}},
        {"filename": "good.jpg"},
    ])
    out = tmp_path / "roi_out"
    calls = []

    def recognize(path):
        calls.append(Path(path).name)
        return _PipelineStub([{"rank": "A", "confidence": 0.8, "status": "REVIEW", "bbox": [0, 0, 4, 4]}])

    code = main(str(out), project_root=root, recognize_fn=recognize)
    assert code == 0
    roi = {r["filename"]: r for r in _read_json(out / "predictions.json")["roi_diagnostic"]}
    assert roi["no_roi.jpg"]["status"] == "missing_roi"
    assert roi["no_roi.jpg"]["reason"]
    assert roi["no_roi.jpg"]["run"] is None
    assert roi["bad_roi.jpg"]["status"] == "invalid_roi"
    assert roi["bad_roi.jpg"]["reason"]
    assert roi["good.jpg"]["status"] == "inference_ok"
    assert roi["good.jpg"]["run"]["ok"] is True
    # 全图 3 次 + 仅 good.jpg 有效 ROI 1 次
    assert len(calls) == 4


def test_manual_review_deduplicated_by_image_and_region(tmp_path):
    from tools.evaluate_real_baseline import main

    root = _make_project(tmp_path, [{"filename": "one.jpg", "holding_id": "holding-42"}])
    out = tmp_path / "review_out"
    assert main(str(out), project_root=root, recognize_fn=_fake_recognize()) == 0
    entries = _read_json(out / "manual_review_required.json")
    keys = [(e["filename"], e["region"]) for e in entries]
    assert len(keys) == len(set(keys))
    assert all(e["holding_id"] == "holding-42" for e in entries)
    assert {e["region"] for e in entries} == {"full_image", "hand"}


def test_protocol_and_integrity_baseline_written_before_first_inference(tmp_path):
    from tools.evaluate_real_baseline import main

    root = _make_project(tmp_path, [{"filename": "one.jpg"}])
    out = tmp_path / "protocol_out"
    seen = {}

    def recognize(path):
        if not seen:
            seen["protocol"] = (out / "evaluation_protocol.json").exists()
            seen["integrity"] = (out / "source_integrity_before.json").exists()
        return _PipelineStub()

    assert main(str(out), project_root=root, recognize_fn=recognize) == 0
    assert seen == {"protocol": True, "integrity": True}
    protocol = _read_json(out / "evaluation_protocol.json")
    assert protocol["input"]["images"][0]["annotation_file_sha256"]
    assert protocol["hashes"]["config_sha256"]
    assert protocol["hashes"]["evaluation_script_sha256"]
    assert protocol["protected_integrity_baseline"]["files"]
    assert protocol["exclusion_rules"]
    assert protocol["roi_rule"]["coordinate_transform"]


def test_integrity_change_returns_nonzero_and_reports_diff(tmp_path):
    from tools.evaluate_real_baseline import main

    root = _make_project(tmp_path, [{"filename": "one.jpg"}])
    out = tmp_path / "integrity_out"

    def recognize(path):
        (root / "config.json").write_text('{"changed":true}', encoding="utf-8")
        return _PipelineStub()

    code = main(str(out), project_root=root, recognize_fn=recognize)
    assert code != 0
    after = _read_json(out / "source_integrity_after.json")
    assert after["unchanged"] is False
    assert after["integrity_status"] == "changed"
    assert "config.json" in after["changes"]["modified"]
    assert _read_json(out / "summary_metrics.json")["integrity"]["status"] == "changed"
    assert "完整性状态：**changed**" in (
        out / "REAL_RECOGNITION_BASELINE_REPORT.md"
    ).read_text(encoding="utf-8")
    assert _read_json(out / "evaluation_status.json")["status"] == "integrity_changed"


def test_formal_metrics_never_claims_computed_when_unimplemented():
    from tools.evaluate_real_baseline import build_formal_metrics
    formal = build_formal_metrics([
        {"level": "formal_truth", "filename": "x.jpg"},
    ])
    assert formal["status"] == "not_implemented"
    assert formal["data_eligible"] is True
    assert formal["tool_capability"] == "not_implemented"
    assert formal["metrics"] is None
    assert "computed" not in formal["status"]


def test_metrics_are_null_without_truth_or_when_truth_invalid():
    manifest = {
        "images": [
            {
                "filename": "a.jpg", "annotation_present": True, "annotation_parse_ok": True,
                "hand_ranks_normalized": ["XX", "A"], "hand_ranks_raw": ["XX", "A"],
                "invalid_ranks": [{"index": 0, "raw": "XX", "reason": "无法标准化"}],
                "holding_id": "h-a",
            },
            {
                "filename": "b.jpg", "annotation_present": False, "annotation_parse_ok": False,
                "hand_ranks_normalized": [], "hand_ranks_raw": [],
                "invalid_ranks": [], "holding_id": None,
            },
        ]
    }
    roi = [
        {"filename": "a.jpg", "status": "inference_ok", "run": {"ok": True, "result": {"results": []}}},
        {"filename": "b.jpg", "status": "missing_roi", "run": None, "reason": "无 ROI"},
    ]
    per_image, summary = build_metrics(manifest, roi)
    assert per_image[0]["metrics"]["all"] is None
    assert per_image[0]["metrics_reason"]
    assert per_image[1]["metrics"]["all"] is None
    assert per_image[1]["metrics_reason"]
    assert summary["metrics_all_results"]["scored_images"] == 0
    assert summary["metrics_all_results"]["precision"] is None


def test_roi_metrics_record_crop_offset_transform(tmp_path):
    from tools.evaluate_real_baseline import main

    root = _make_project(tmp_path, [{"filename": "one.jpg", "annotation": {"regions": {"hand": [8, 4, 16, 16]}}}])
    out = tmp_path / "offset_out"
    assert main(str(out), project_root=root, recognize_fn=_fake_recognize()) == 0
    roi = _read_json(out / "predictions.json")["roi_diagnostic"][0]
    assert roi["source_offset"] == [8, 4]
    assert roi["coordinate_transform"]["prediction_space"] == "crop"
    assert roi["coordinate_transform"]["crop_origin_in_source"] == [8, 4]
    assert "px + 8" in roi["coordinate_transform"]["source_bbox_from_crop_bbox"]

# ---- 第二轮资格 / 诊断 / 完整性回归 ----

def _eligibility_chain(tmp_path: Path, filename: str, annotation: dict, name: str) -> dict:
    from tools.evaluate_real_baseline import build_eligibility, build_manifest

    root = _make_project(tmp_path, [{"filename": filename, "annotation": annotation}], name=name)
    manifest = build_manifest(root, sorted((root / "dataset" / "raw").glob("*.jpg")))
    return {e["filename"]: e for e in build_eligibility(manifest)}[filename]


def test_review_uncertainty_with_human_confirmation_blocks_formal():
    meta = {
        "sha256_consistent": True,
        "dimension_consistent": True,
        "has_human_confirmation": True,
        "has_full_human_confirmation": True,
        "confirmed_regions": ["hand"],
        "evaluation_regions": ["hand"],
        "has_rank_list": True,
        "has_full_coverage": True,
        "has_review_or_uncertain": True,
        "coverage": {"declared_regions": ["hand"], "full_image": True},
    }
    e = assess_eligibility(meta)
    assert e["level"] not in ("formal_truth", "formal_partial")
    assert e["eligible_for_formal_score"] is False
    assert e["eligible_for_whole_image_formal_score"] is False


@pytest.mark.parametrize("record", [
    {"confirmed": True, "reviewer_type": "model", "reviewer": "Muse", "status": "confirmed", "scope": "full_image"},
    {"confirmed": True, "reviewer_type": "vlm", "reviewer": "vision-model", "scope": "full_image"},
    {"confirmed": True, "reviewer_type": "machine", "reviewer": "auto-reviewer", "scope": "full_image"},
    {"confirmed": True, "reviewer": "Muse", "status": "confirmed", "scope": "full_image"},
])
def test_model_machine_vlm_reviewer_is_not_human(record):
    from tools.evaluate_real_baseline import _find_human_confirmation

    result = _find_human_confirmation({"human_confirmation": record}, ["hand"])
    assert result["found"] is False
    assert result["rejected_records"]
    assert result["rejected_records"][0]["reason"]


def test_table_only_confirmation_does_not_qualify_hand_chain(tmp_path):
    e = _eligibility_chain(
        tmp_path,
        "table_only.jpg",
        {
            "regions": {"hand": [0, 0, 16, 16], "table": [0, 16, 16, 16]},
            "human_confirmation": {
                "confirmed": True,
                "confirmed_by": "human-a",
                "reviewer_type": "human",
                "record_id": "confirm-table",
                "scope": "table",
            },
        },
        name="table_only_project",
    )
    assert e["level"] not in ("formal_truth", "formal_partial")
    assert e["human_confirmation"]["confirmed_regions"] == ["table"]
    assert e["human_confirmation"]["target_evaluation_regions"] == ["hand"]
    assert e["human_confirmation"]["records"][0]["applies_to_target"] is False
    assert e["rank_multiset_formal_eligible"] is False


@pytest.mark.parametrize("scope", [None, "mystery-region"])
def test_missing_or_unrecognized_scope_does_not_expand_to_all_regions(tmp_path, scope):
    record = {
        "confirmed": True,
        "confirmed_by": "human-a",
        "reviewer_type": "human",
        "record_id": "confirm-unknown-scope",
    }
    if scope is not None:
        record["scope"] = scope
    e = _eligibility_chain(
        tmp_path,
        "unknown_scope.jpg",
        {
            "regions": {"hand": [0, 0, 16, 16], "table": [0, 16, 16, 16]},
            "human_confirmation": record,
        },
        name=f"unknown_scope_project_{'missing' if scope is None else 'bad'}",
    )
    assert e["level"] not in ("formal_truth", "formal_partial")
    assert e["human_confirmation"]["confirmed_regions"] == []
    assert e["human_confirmation"]["records"][0]["scope_status"] in (
        "missing", "unrecognized", "incomplete"
    )
    assert e["rank_multiset_formal_eligible"] is False


def test_explicit_hand_scope_keeps_partial_rank_multiset_qualification(tmp_path):
    e = _eligibility_chain(
        tmp_path,
        "hand_scope.jpg",
        {
            "regions": {"hand": [0, 0, 16, 16]},
            "human_confirmation": {
                "confirmed": True,
                "confirmed_by": "human-a",
                "reviewer_type": "human",
                "record_id": "confirm-hand",
                "scope": "hand",
            },
        },
        name="hand_scope_project",
    )
    assert e["level"] == "formal_partial"
    assert e["eligible_for_whole_image_formal_score"] is False
    assert e["human_confirmation"]["confirmed_regions"] == ["hand"]
    assert e["human_confirmation"]["target_evaluation_regions"] == ["hand"]
    assert e["human_confirmation"]["records"][0]["applies_to_target"] is True
    assert e["rank_multiset_formal_eligible"] is True
    assert e["localization_formal_eligible"] is False


def test_box_only_uncertainty_does_not_negate_confirmed_rank_multiset(tmp_path):
    e = _eligibility_chain(
        tmp_path,
        "box_uncertain.jpg",
        {
            "regions": {"hand": [0, 0, 16, 16]},
            "glyphs": [
                {"rank": "A", "center_precision": "pending"},
                {"rank": "K", "center_precision": "pending"},
            ],
            "notes": "牌点框中心待人工确认",
            "human_confirmation": {
                "confirmed": True,
                "confirmed_by": "human-a",
                "reviewer_type": "human",
                "record_id": "confirm-hand-box",
                "scope": "hand",
            },
        },
        name="box_uncertain_project",
    )
    assert e["level"] == "formal_partial"
    assert e["rank_multiset_formal_eligible"] is True
    assert e["localization_formal_eligible"] is False
    assert e["box_truth_uncertain"] is True
    assert e["has_review_or_uncertain"] is False


def test_hash_and_dimension_mismatch_excluded_from_diagnostic_chain(tmp_path):
    from tools.evaluate_real_baseline import main

    root = _make_project(tmp_path, [
        {"filename": "bad_hash.jpg", "annotation": {"sha256": "0" * 64}},
        {"filename": "bad_dims.jpg", "annotation": {"width": 1, "height": 1}},
        {"filename": "good.jpg"},
    ], name="metric_exclusion_project")
    out = tmp_path / "metric_exclusion_out"
    code = main(str(out), project_root=root, recognize_fn=_fake_recognize([
        {"rank": "A", "confidence": 0.8, "status": "REVIEW", "bbox": [0, 0, 4, 4]}
    ]))
    assert code == 0

    per = {p["filename"]: p for p in _read_json(out / "per_image_metrics.json")}
    for name, keyword in (("bad_hash.jpg", "哈希"), ("bad_dims.jpg", "尺寸")):
        assert per[name]["metrics"]["all"] is None
        assert per[name]["metrics_reason"]
        assert keyword in per[name]["metrics_reason"]
        assert per[name]["pred_all"] == {"A": 1}
        assert per[name]["excluded_from_diagnostic"] is True

    summary = _read_json(out / "summary_metrics.json")["machine_reference_diagnostic"]
    assert summary["metrics_all_results"]["scored_images"] == 1
    exclusions = {e["filename"]: e["reason"] for e in summary["excluded_images"]}
    assert "bad_hash.jpg" in exclusions and "哈希" in exclusions["bad_hash.jpg"]
    assert "bad_dims.jpg" in exclusions and "尺寸" in exclusions["bad_dims.jpg"]


def _scan_result(files: dict, errors=None) -> dict:
    return {
        "root": "fixture",
        "files": dict(files),
        "count": len(files),
        "excluded_paths": [],
        "exclusion_rules": [],
        "skipped_symlinks": [],
        "errors": list(errors or []),
    }


def test_integrity_status_verified_when_both_scans_clean_and_equal():
    from tools.evaluate_real_baseline import check_integrity

    result = check_integrity(_scan_result({"a": "1"}), _scan_result({"a": "1"}))
    assert result["status"] == "verified"
    assert result["unchanged"] is True
    assert result["before_error_count"] == 0
    assert result["after_error_count"] == 0


def test_integrity_status_unverifiable_when_any_scan_has_errors():
    from tools.evaluate_real_baseline import check_integrity

    err = {"path": "a", "error": "PermissionError: denied"}
    result = check_integrity(
        _scan_result({}, [err]),
        _scan_result({}, [err]),
    )
    assert result["status"] == "unverifiable"
    assert result["unchanged"] is False
    assert result["before_error_count"] == 1
    assert result["after_error_count"] == 1
    assert result["before_errors"] == [err]


def test_main_unverifiable_integrity_returns_nonzero_and_reports_errors(tmp_path, monkeypatch):
    import tools.evaluate_real_baseline as evaluator

    root = _make_project(tmp_path, [{"filename": "one.jpg"}], name="integrity_error_project")
    out = tmp_path / "integrity_error_out"
    real_scan = evaluator._source_integrity

    def scan_with_errors(project_root, exclude_paths=None):
        result = real_scan(project_root, exclude_paths=exclude_paths)
        result["errors"] = [{"path": "config.json", "error": "PermissionError: denied"}]
        return result

    monkeypatch.setattr(evaluator, "_source_integrity", scan_with_errors)
    code = evaluator.main(str(out), project_root=root, recognize_fn=_fake_recognize())
    assert code != 0

    summary = _read_json(out / "summary_metrics.json")
    integrity = summary["integrity"]
    assert integrity["status"] == "unverifiable"
    assert integrity["before_error_count"] == 1
    assert integrity["after_error_count"] == 1
    assert integrity["before_errors"][0]["path"] == "config.json"
    assert integrity["after_errors"][0]["path"] == "config.json"

    report = (out / "REAL_RECOGNITION_BASELINE_REPORT.md").read_text(encoding="utf-8")
    assert "unverifiable" in report
    assert "PermissionError" in report
    evaluation_status = _read_json(out / "evaluation_status.json")
    assert evaluation_status["status"] == "integrity_unverifiable"

# ---- 第三轮：人工身份来源必须显式且可追溯 ----

_IDENTITY_ACTOR_FIELDS = ("confirmed_by", "user", "operator", "actor")
_AUTOMATED_IDENTITY_VALUES = ("system", "bot", "automation-service")


@pytest.mark.parametrize("field", _IDENTITY_ACTOR_FIELDS)
@pytest.mark.parametrize("value", _AUTOMATED_IDENTITY_VALUES)
@pytest.mark.parametrize("explicit_human_type", [False, True], ids=["implicit_type", "conflicting_human_type"])
def test_automated_actor_value_never_counts_as_human(field, value, explicit_human_type):
    from tools.evaluate_real_baseline import _find_human_confirmation

    record = {
        "confirmed": True,
        field: value,
        "scope": "hand",
        "record_id": f"automated-{field}-{value}",
    }
    if explicit_human_type:
        record["reviewer_type"] = "human"
    result = _find_human_confirmation({"human_confirmation": record}, ["hand"])
    assert result["found"] is False
    assert result["records"] == []
    assert result["rejected_records"]
    assert result["rejected_records"][0]["reason"]


@pytest.mark.parametrize("identity_type", ["external", "third_party", "unknown", "username", "unknown_user", "human-like"])
def test_unknown_identity_type_is_not_human(identity_type):
    from tools.evaluate_real_baseline import _find_human_confirmation

    result = _find_human_confirmation({
        "human_confirmation": {
            "confirmed": True,
            "confirmed_by": "alice",
            "reviewer_type": identity_type,
            "scope": "hand",
        }
    }, ["hand"])
    assert result["found"] is False
    assert result["records"] == []
    assert "身份" in result["rejected_records"][0]["reason"]


def test_implicit_system_confirmed_by_cannot_grant_formal_qualification_chain(tmp_path):
    e = _eligibility_chain(
        tmp_path,
        "implicit_system.jpg",
        {
            "regions": {"hand": [0, 0, 16, 16]},
            "human_confirmation": {
                "confirmed": True,
                "confirmed_by": "system",
                "record_id": "implicit-system",
                "scope": "hand",
            },
        },
        name="implicit_system_project",
    )
    assert e["human_confirmation"]["found"] is False
    assert e["level"] not in ("formal_truth", "formal_partial")
    assert e["rank_multiset_formal_eligible"] is False
    assert e["human_confirmation"]["rejected_records"][0]["reason"]


@pytest.mark.parametrize("record", [
    {"reviewer_type": "human", "confirmed_by": "alice"},
    {"reviewer_type": "manual", "user": "alice"},
    {"actor_type": "user", "operator": "alice"},
    {"identity_type": "human-reviewer", "actor": "alice"},
    {"confirmation_source": "manual_confirmation", "confirmed_by": "alice"},
    {"source_type": "human", "confirmed_by": "alice"},
    {"reviewer_type": "human", "reviewer": "alice"},
])
def test_explicit_human_identity_declarations_remain_supported(record):
    from tools.evaluate_real_baseline import _find_human_confirmation

    payload = {"confirmed": True, "scope": "hand", "record_id": "explicit-human", **record}
    result = _find_human_confirmation({"human_confirmation": payload}, ["hand"])
    assert result["found"] is True
    assert len(result["records"]) == 1
    assert result["records"][0]["applies_to_target"] is True
    assert result["records"][0]["identity_type"]
    assert result["rejected_records"] == []