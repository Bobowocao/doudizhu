"""手牌人工复核包与校验工具测试。"""
import copy
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

import numpy as np
import pytest

PROJECT_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT_ROOT))

from vision.image_io import write_image
from tools.prepare_hand_review import (
    SCHEMA_VERSION,
    VALIDATION_SCHEMA_VERSION,
    parse_rank_input,
    prepare_pack,
    validate_human_identity,
    validate_review,
)


def _sha256(path: Path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def _write_image(path: Path, color) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    img = np.zeros((120, 80, 3), dtype=np.uint8)
    img[:] = color
    img[10:40, 5:55] = (40, 180, 80)
    write_image(path, img)


def _make_project(tmp_path: Path, name: str = "项目_中文") -> Path:
    root = tmp_path / name
    raw = root / "dataset" / "raw"
    ann_dir = root / "dataset" / "annotations"
    raw.mkdir(parents=True)
    ann_dir.mkdir(parents=True)
    specs = [
        ("截图_甲.jpg", ["大王", "小王", "A", "A", "K", "10"], "牌局_甲", "持牌_甲", (10, 20, 30)),
        ("截图_乙.jpg", ["2", "2", "Q"], None, None, (200, 100, 20)),
    ]
    for filename, ranks, game_id, holding_id, color in specs:
        image_path = raw / filename
        _write_image(image_path, color)
        width, height = 80, 120
        annotation = {
            "annotation_version": "fixture-hand-review-v1",
            "screenshot_id": Path(filename).stem,
            "filename": filename,
            "width": width,
            "height": height,
            "sha256": _sha256(image_path),
            "game_id": game_id,
            "holding_id": holding_id,
            "regions": {"hand": [5, 10, 50, 30]},
            "glyphs": [{"rank": rank} for rank in ranks],
            "notes": "合成夹具的机器候选标注，非人工确认",
        }
        ann_dir.joinpath(Path(filename).stem + ".json").write_text(
            json.dumps(annotation, ensure_ascii=False, indent=2), encoding="utf-8"
        )
    return root


def _prepare(tmp_path: Path, root: Path, name: str = "复核包_中文"):
    out = tmp_path / name
    summary = prepare_pack(out, project_root=root)
    return out, summary


def _review_path(out: Path) -> Path:
    return out / "review_template.json"


def _read_review(out: Path) -> dict:
    return json.loads(_review_path(out).read_text(encoding="utf-8"))


def _write_review(path: Path, data: dict) -> None:
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")


def _confirm(item: dict, ranks=None, **overrides) -> None:
    item["human_review"].update({
        "review_status": "confirmed",
        "ranks": list(ranks if ranks is not None else ["大王", "小王", "A", "A", "K", "10"]),
        "reviewer_id": "张三",
        "identity_type": "human",
        "scope": "hand",
        "content": "rank_multiset",
        "confirmed_at": "2026-11-05T12:00:00+08:00",
        "uncertainty": "",
        "notes": "合成测试人工确认",
    })
    item["human_review"].update(overrides)


def _validate(tmp_path: Path, review_path: Path, root: Path, name: str) -> dict:
    return validate_review(review_path, tmp_path / name, project_root=root)


def _cli_env():
    env = os.environ.copy()
    env.pop("PYTHONPATH", None)
    env["QT_QPA_PLATFORM"] = "offscreen"
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    # 固定子进程输出编码，避免随宿主环境变量或系统区域设置而漂移。
    env["PYTHONIOENCODING"] = "utf-8"
    return env


def _run_cli(args):
    return subprocess.run(
        [sys.executable, "-B", "-m", "tools.prepare_hand_review", *args],
        cwd=str(PROJECT_ROOT),
        env=_cli_env(),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=120,
    )


# ---- 记录格式与初始包 ----

def test_initial_pack_has_blank_human_answers_and_separate_candidates(tmp_path):
    root = _make_project(tmp_path)
    out, summary = _prepare(tmp_path, root)

    assert summary["status"] == "prepared"
    assert summary["total_items"] == 2
    for name in ("index.html", "review_template.json", "manifest.json", "README.md"):
        assert (out / name).is_file()

    review = _read_review(out)
    assert review["schema_version"] == SCHEMA_VERSION
    assert review["scope"] == {"region": "hand", "content": "rank_multiset"}
    assert len(review["items"]) == 2
    for item in review["items"]:
        assert item["image"]["source_relative_path"].startswith("dataset/raw/")
        assert len(item["image"]["sha256"]) == 64
        assert item["image"]["width"] == 80
        assert item["image"]["height"] == 120
        assert item["machine_candidate"]["ranks"]
        assert item["machine_candidate"]["status"] == "candidate_not_human_confirmed"
        assert item["human_review"] == {
            "review_status": "unreviewed",
            "ranks": [],
            "uncertainty": "",
            "notes": "",
            "reviewer_id": None,
            "identity_type": None,
            "scope": "hand",
            "content": "rank_multiset",
            "confirmed_at": None,
        }
        assert (out / item["image"]["asset_relative_path"]).is_file()
        assert item["roi"]["status"] == "ok"
        assert (out / item["roi"]["asset_relative_path"]).is_file()

    html = (out / "index.html").read_text(encoding="utf-8")
    assert "候选，尚未人工确认" in html
    assert "复制候选" in html
    assert "已确认手牌点数" in html
    assert 'id="export-review"' in html
    assert 'class="save-item"' in html
    assert "review_result.json" in html


def test_prepare_records_source_hashes_and_annotation_evidence(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))

    assert manifest["schema_version"] == SCHEMA_VERSION
    assert manifest["source_image_count"] == 2
    by_name = {Path(i["image"]["source_relative_path"]).name: i for i in manifest["items"]}
    item = by_name["截图_甲.jpg"]
    source_path = root / item["image"]["source_relative_path"]
    annotation_path = root / item["annotation"]["source_relative_path"]
    assert item["image"]["sha256"] == _sha256(source_path)
    assert item["annotation"]["sha256"] == _sha256(annotation_path)
    assert item["annotation"]["present"] is True
    assert item["machine_candidate"]["ranks"] == ["大王", "小王", "A", "A", "K", "10"]

    second = by_name["截图_乙.jpg"]
    assert second["game_id"] is None
    assert second["holding_id"] is None


def test_parse_rank_input_keeps_duplicates_and_jokers():
    ranks = parse_rank_input("大王, 小王，A A；K 10")
    assert ranks == ["大王", "小王", "A", "A", "K", "10"]
    assert parse_rank_input("大 小 2 2") == ["大王", "小王", "2", "2"]
    with pytest.raises(ValueError):
        parse_rank_input("A XX K")


@pytest.mark.parametrize("identity_type", ["human", "manual", "human_reviewer", "人工复核"])
def test_legal_human_identity_values_are_supported(identity_type):
    ok, reason = validate_human_identity(identity_type, "张三")
    assert ok is True
    assert reason is None


@pytest.mark.parametrize("identity_type,reviewer_id", [
    ("system", "张三"),
    ("external", "张三"),
    ("human", "system"),
    ("human", "bot"),
    ("human", "automation-service"),
    (None, "张三"),
    ("human", None),
])
def test_invalid_or_automated_identity_is_rejected(identity_type, reviewer_id):
    ok, reason = validate_human_identity(identity_type, reviewer_id)
    assert ok is False
    assert reason


# ---- 校验：未完成与合法确认 ----

def test_validate_initial_pack_is_structurally_valid_but_incomplete(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    report = _validate(tmp_path, _review_path(out), root, "校验_初始")

    summary = report["summary"]
    assert summary["total_items"] == 2
    assert summary["effective_confirmations"] == 0
    assert summary["unreviewed"] == 2
    assert summary["uncertain"] == 0
    assert summary["invalid_items"] == 0
    assert summary["validation_status"] == "valid"
    assert summary["completion_status"] == "incomplete"
    assert "hand rank_multiset" in report["limited_to"]
    assert report["schema_version"] == VALIDATION_SCHEMA_VERSION
    verification_out = tmp_path / "校验_初始"
    assert (verification_out / "validation_report.json").is_file()
    markdown = (verification_out / "validation_summary.md").read_text(encoding="utf-8")
    assert "有效人工确认：0" in markdown
    assert "未复核：2" in markdown


@pytest.mark.parametrize("identity_type", ["human", "manual", "human_reviewer", "人工复核"])
def test_legal_confirmed_hand_multiset_is_accepted(tmp_path, identity_type):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root, name=f"复核包_{identity_type}")
    review = _read_review(out)
    _confirm(review["items"][0], identity_type=identity_type)
    _write_review(_review_path(out), review)

    report = _validate(tmp_path, _review_path(out), root, f"校验_{identity_type}")
    summary = report["summary"]
    assert summary["effective_confirmations"] == 1
    assert summary["invalid_items"] == 0
    assert summary["completion_status"] == "partial"
    assert report["items"][0]["record_status"] == "valid_confirmed"
    assert report["items"][0]["confirmed_ranks"] == ["大王", "小王", "A", "A", "K", "10"]
    assert report["items"][1]["record_status"] == "valid_unreviewed"


def test_unreviewed_and_uncertain_items_never_count_as_confirmed(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    review["items"][0]["human_review"]["ranks"] = ["A"]
    review["items"][1]["human_review"].update({
        "review_status": "uncertain",
        "ranks": ["K"],
        "uncertainty": "截图模糊，无法可靠辨认",
    })
    _write_review(_review_path(out), review)

    report = _validate(tmp_path, _review_path(out), root, "校验_未完成")
    assert report["summary"]["effective_confirmations"] == 0
    assert report["summary"]["unreviewed"] == 1
    assert report["summary"]["uncertain"] == 1
    assert report["summary"]["validation_status"] == "valid"


def test_confirmed_empty_answer_cannot_use_machine_candidate_as_fallback(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    assert review["items"][0]["machine_candidate"]["ranks"]
    _confirm(review["items"][0], ranks=[])
    _write_review(_review_path(out), review)

    report = _validate(tmp_path, _review_path(out), root, "校验_空答案")
    assert report["summary"]["effective_confirmations"] == 0
    assert report["summary"]["invalid_items"] >= 1
    assert any("人工答案" in e for e in report["items"][0]["errors"])


@pytest.mark.parametrize("overrides,keyword", [
    ({"reviewer_id": ""}, "复核人"),
    ({"identity_type": "system"}, "身份"),
    ({"identity_type": "external"}, "身份"),
    ({"confirmed_at": None}, "确认时间"),
    ({"confirmed_at": "not-a-time"}, "确认时间"),
    ({"scope": "full_image"}, "scope"),
    ({"content": "full_image"}, "rank_multiset"),
    ({"ranks": ["XX"]}, "点数"),
    ({"ranks": [10]}, "点数"),
    ({"ranks": ["A", "A", "A", "A", "A"]}, "张数"),
    ({"reviewer_id": 123}, "复核人"),
    ({"identity_type": 123}, "身份"),
])
def test_invalid_confirmation_fields_are_rejected(tmp_path, overrides, keyword):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root, name=f"复核包_非法_{keyword}")
    review = _read_review(out)
    _confirm(review["items"][0], **overrides)
    _write_review(_review_path(out), review)

    report = _validate(tmp_path, _review_path(out), root, f"校验_非法_{keyword}")
    assert report["summary"]["validation_status"] == "invalid"
    assert report["summary"]["effective_confirmations"] == 0
    assert report["summary"]["invalid_items"] >= 1
    assert any(keyword in err for err in report["items"][0]["errors"])


# ---- 绑定、路径、哈希和尺寸 ----

def test_duplicate_image_binding_is_rejected(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    duplicate = copy.deepcopy(review["items"][0])
    duplicate["review_id"] = duplicate["review_id"] + "-duplicate"
    review["items"].append(duplicate)
    _write_review(_review_path(out), review)

    report = _validate(tmp_path, _review_path(out), root, "校验_重复")
    assert report["summary"]["validation_status"] == "invalid"
    assert report["summary"]["effective_confirmations"] == 0
    assert report["summary"]["invalid_items"] >= 2
    assert report["global_errors"] or any("重复" in e for item in report["items"] for e in item["errors"])


@pytest.mark.parametrize("bad_path", ["../outside.jpg", "dataset/raw/../../outside.jpg"])
def test_path_traversal_is_rejected(tmp_path, bad_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    review["items"][0]["image"]["source_relative_path"] = bad_path
    _write_review(_review_path(out), review)

    report = _validate(tmp_path, _review_path(out), root, "校验_路径")
    assert report["summary"]["validation_status"] == "invalid"
    assert any("路径" in e for e in report["items"][0]["errors"])


def test_absolute_image_path_is_rejected(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    review["items"][0]["image"]["source_relative_path"] = str(root / "dataset" / "raw" / "截图_甲.jpg")
    _write_review(_review_path(out), review)
    report = _validate(tmp_path, _review_path(out), root, "校验_绝对路径")
    assert report["summary"]["validation_status"] == "invalid"
    assert any("相对路径" in e or "路径" in e for e in report["items"][0]["errors"])


def test_dimension_hash_and_annotation_mismatch_are_rejected(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)

    review = _read_review(out)
    review["items"][0]["image"]["width"] = 1
    _write_review(_review_path(out), review)
    report_dim = _validate(tmp_path, _review_path(out), root, "校验_尺寸")
    assert report_dim["summary"]["validation_status"] == "invalid"
    assert any("尺寸" in e for e in report_dim["items"][0]["errors"])

    out2, _ = _prepare(tmp_path, root, name="复核包_哈希")
    review2 = _read_review(out2)
    review2["items"][0]["annotation"]["sha256"] = "0" * 64
    _write_review(_review_path(out2), review2)
    report_ann = _validate(tmp_path, _review_path(out2), root, "校验_标注哈希")
    assert report_ann["summary"]["validation_status"] == "invalid"
    assert any("标注" in e or "哈希" in e for e in report_ann["items"][0]["errors"])

    out3, _ = _prepare(tmp_path, root, name="复核包_原图变化")
    image_path = root / "dataset" / "raw" / "截图_甲.jpg"
    _write_image(image_path, (1, 2, 3))
    report_img = _validate(tmp_path, _review_path(out3), root, "校验_原图哈希")
    assert report_img["summary"]["validation_status"] == "invalid"
    changed_item = next(item for item in report_img["items"] if item["filename"] == "截图_甲.jpg")
    assert any("图片" in e and "哈希" in e for e in changed_item["errors"])


def test_chinese_paths_and_chinese_reviewer_are_supported(tmp_path):
    root = _make_project(tmp_path, name="中文工程_复核")
    out, _ = _prepare(tmp_path, root, name="中文复核包_最终")
    review = _read_review(out)
    _confirm(review["items"][0], reviewer_id="李四", identity_type="人工复核")
    _write_review(_review_path(out), review)
    report = _validate(tmp_path, _review_path(out), root, "中文校验输出")
    assert report["summary"]["effective_confirmations"] == 1
    assert report["items"][0]["reviewer_id"] == "李四"


# ---- 输出保护与真实 CLI ----

def test_existing_prepare_and_validate_outputs_are_not_touched(tmp_path):
    root = _make_project(tmp_path)
    out = tmp_path / "已有复核包"
    out.mkdir()
    known = out / "known.bin"
    known.write_bytes(b"do-not-change")
    with pytest.raises(FileExistsError):
        prepare_pack(out, project_root=root)
    assert known.read_bytes() == b"do-not-change"
    assert sorted(p.name for p in out.iterdir()) == ["known.bin"]

    good_out, _ = _prepare(tmp_path, root)
    val_out = tmp_path / "已有校验"
    val_out.mkdir()
    known2 = val_out / "known.bin"
    known2.write_bytes(b"do-not-change-validation")
    with pytest.raises(FileExistsError):
        validate_review(_review_path(good_out), val_out, project_root=root)
    assert known2.read_bytes() == b"do-not-change-validation"
    assert sorted(p.name for p in val_out.iterdir()) == ["known.bin"]


def test_prepare_and_validate_real_cli_subprocess(tmp_path):
    root = _make_project(tmp_path)
    out = tmp_path / "CLI复核包"
    prepare = _run_cli(["prepare", str(out), "--project-root", str(root)])
    assert prepare.returncode == 0, prepare.stderr
    assert "prepared" in prepare.stdout
    assert (out / "index.html").is_file()
    assert (out / "review_template.json").is_file()

    val_out = tmp_path / "CLI校验"
    validate = _run_cli(["validate", str(out / "review_template.json"), str(val_out), "--project-root", str(root)])
    assert validate.returncode == 0, validate.stderr
    assert "validation_status=valid" in validate.stdout
    report = json.loads((val_out / "validation_report.json").read_text(encoding="utf-8"))
    assert report["summary"]["effective_confirmations"] == 0


def test_cli_rejects_existing_output_and_returns_nonzero(tmp_path):
    root = _make_project(tmp_path)
    out = tmp_path / "已存在CLI"
    out.mkdir()
    known = out / "known.txt"
    known.write_text("keep", encoding="utf-8")
    proc = _run_cli(["prepare", str(out), "--project-root", str(root)])
    assert proc.returncode == 2
    assert known.read_text(encoding="utf-8") == "keep"
    assert "exists" in proc.stderr.lower() or "已存在" in proc.stderr


def test_cli_invalid_review_returns_one_and_writes_report(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    _confirm(review["items"][0], ranks=[])
    _write_review(_review_path(out), review)
    val_out = tmp_path / "CLI非法校验"
    proc = _run_cli(["validate", str(_review_path(out)), str(val_out), "--project-root", str(root)])
    assert proc.returncode == 1
    report = json.loads((val_out / "validation_report.json").read_text(encoding="utf-8"))
    assert report["summary"]["validation_status"] == "invalid"
    assert report["summary"]["effective_confirmations"] == 0

def test_invalid_schema_and_malformed_json_are_reported(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)

    review = _read_review(out)
    review["schema_version"] = "bad-schema"
    _write_review(_review_path(out), review)
    report_schema = _validate(tmp_path, _review_path(out), root, "校验_坏schema")
    assert report_schema["summary"]["validation_status"] == "invalid"
    assert any("schema_version" in e for e in report_schema["global_errors"])

    bad_json = tmp_path / "坏复核.json"
    bad_json.write_text("{not-json", encoding="utf-8")
    report_json = _validate(tmp_path, bad_json, root, "校验_坏JSON")
    assert report_json["summary"]["validation_status"] == "invalid"
    assert report_json["summary"]["effective_confirmations"] == 0
    assert any("解析失败" in e or "读取" in e for e in report_json["global_errors"])


def test_missing_annotation_and_invalid_roi_keep_original_and_reason(tmp_path):
    root = _make_project(tmp_path)
    ann_jia = root / "dataset" / "annotations" / "截图_甲.json"
    ann_yi = root / "dataset" / "annotations" / "截图_乙.json"
    ann_jia.unlink()
    second = json.loads(ann_yi.read_text(encoding="utf-8"))
    second["regions"]["hand"] = [-1, 0, 50, 30]
    ann_yi.write_text(json.dumps(second, ensure_ascii=False, indent=2), encoding="utf-8")

    out, _ = _prepare(tmp_path, root, name="复核包_ROI异常")
    review = _read_review(out)
    by_name = {item["image"]["filename"]: item for item in review["items"]}
    jia = by_name["截图_甲.jpg"]
    yi = by_name["截图_乙.jpg"]
    assert jia["annotation"]["present"] is False
    assert jia["roi"]["status"] == "unavailable"
    assert "原标注不存在" in jia["roi"]["reason"]
    assert yi["roi"]["status"] == "unavailable"
    assert "ROI" in yi["roi"]["reason"]
    assert (out / jia["image"]["asset_relative_path"]).is_file()
    assert (out / yi["image"]["asset_relative_path"]).is_file()
    html = (out / "index.html").read_text(encoding="utf-8")
    assert "原标注不存在" in html
    assert "ROI" in html

    report = _validate(tmp_path, _review_path(out), root, "校验_ROI异常")
    assert report["summary"]["validation_status"] == "valid"
    assert report["summary"]["effective_confirmations"] == 0

def test_nonconfirmation_field_types_are_still_validated(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    review["items"][0]["human_review"].update({
        "reviewer_id": 123,
        "identity_type": 456,
        "notes": 789,
        "uncertainty": [],
    })
    review["items"][0]["game_id"] = 1
    review["items"][0]["holding_id"] = 2
    _write_review(_review_path(out), review)
    report = _validate(tmp_path, _review_path(out), root, "校验_字段类型")
    assert report["summary"]["validation_status"] == "invalid"
    assert any("字符串" in e for e in report["items"][0]["errors"])


def test_image_filename_and_annotation_must_follow_source_image_binding(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    item, other = review["items"]
    assert item["image"]["source_relative_path"] != other["image"]["source_relative_path"]
    assert item["image"]["sha256"] != other["image"]["sha256"]
    original_image = copy.deepcopy(item["image"])
    _confirm(item)
    item["image"]["filename"] = other["image"]["filename"]
    item["annotation"] = copy.deepcopy(other["annotation"])
    assert item["image"]["source_relative_path"] == original_image["source_relative_path"]
    assert item["image"]["sha256"] == original_image["sha256"]
    _write_review(_review_path(out), review)

    report = _validate(tmp_path, _review_path(out), root, "校验_图片绑定篡改")

    assert report["summary"]["validation_status"] == "invalid"
    assert report["summary"]["effective_confirmations"] == 0
    assert report["items"][0]["record_status"] == "invalid"
    assert any("绑定" in error or "文件名" in error for error in report["items"][0]["errors"])


def test_confirmed_item_with_uncertainty_is_invalid(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    _confirm(review["items"][0], uncertainty="截图模糊，无法确认")
    _write_review(_review_path(out), review)

    report = _validate(tmp_path, _review_path(out), root, "校验_确认仍不确定")

    assert report["summary"]["validation_status"] == "invalid"
    assert report["summary"]["effective_confirmations"] == 0
    assert any("uncertainty" in error or "不确定" in error for error in report["items"][0]["errors"])


def test_confirmed_item_with_whitespace_uncertainty_is_accepted(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    _confirm(review["items"][0], uncertainty=" \t\n ")
    _write_review(_review_path(out), review)

    report = _validate(tmp_path, _review_path(out), root, "校验_空白不确定说明")

    assert report["summary"]["validation_status"] == "valid"
    assert report["summary"]["effective_confirmations"] == 1


@pytest.mark.parametrize(("field_path", "bad_value", "error_fragment"), [
    (("image", "sha256"), None, "SHA-256"),
    (("image", "filename"), [], "filename"),
    (("image", "width"), {}, "宽度"),
    (("image", "height"), [120], "高度"),
    (("image", "source_relative_path"), {}, "路径"),
    (("annotation",), [], "annotation"),
    (("machine_candidate", "ranks"), {}, "machine_candidate.ranks"),
])
def test_cli_reports_malformed_field_types_without_aborting(
    tmp_path, field_path, bad_value, error_fragment
):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    _confirm(review["items"][0])
    target = review["items"][0]
    for key in field_path[:-1]:
        target = target[key]
    target[field_path[-1]] = bad_value
    _write_review(_review_path(out), review)
    val_out = tmp_path / "CLI字段类型校验"

    proc = _run_cli([
        "validate", str(_review_path(out)), str(val_out), "--project-root", str(root)
    ])

    assert proc.returncode == 1, proc.stderr
    assert (val_out / "validation_report.json").is_file()
    assert (val_out / "validation_summary.md").is_file()
    report = json.loads((val_out / "validation_report.json").read_text(encoding="utf-8"))
    assert report["summary"]["validation_status"] == "invalid"
    assert report["summary"]["effective_confirmations"] == 0
    errors = report["items"][0]["errors"]
    assert any(error_fragment in error for error in errors), errors


def test_cli_reports_unhashable_review_id_and_still_writes_report(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    _confirm(review["items"][0])
    review["items"][0]["review_id"] = []
    _write_review(_review_path(out), review)
    val_out = tmp_path / "CLI非法review_id"

    proc = _run_cli([
        "validate", str(_review_path(out)), str(val_out), "--project-root", str(root)
    ])

    assert proc.returncode == 1
    assert (val_out / "validation_report.json").is_file()
    assert (val_out / "validation_summary.md").is_file()
    report = json.loads((val_out / "validation_report.json").read_text(encoding="utf-8"))
    assert report["summary"]["validation_status"] == "invalid"
    assert report["summary"]["effective_confirmations"] == 0
    assert any("review_id" in error for error in report["items"][0]["errors"])



def test_duplicate_image_hash_binding_is_case_insensitive(tmp_path):
    root = _make_project(tmp_path)
    out, _ = _prepare(tmp_path, root)
    review = _read_review(out)
    _confirm(review["items"][0])
    review["items"][0]["image"]["sha256"] = review["items"][0]["image"]["sha256"].upper()
    review["items"][1]["image"]["sha256"] = review["items"][0]["image"]["sha256"].lower()
    _write_review(_review_path(out), review)

    report = _validate(tmp_path, _review_path(out), root, "校验_哈希大小写重复")

    assert report["summary"]["validation_status"] == "invalid"
    assert report["summary"]["effective_confirmations"] == 0
    assert report["summary"]["invalid_items"] == 2
    assert any("SHA-256 绑定重复" in error for item in report["items"] for error in item["errors"])
