"""Step 2A 视觉复核：原始未改、修正完整、坐标合法、状态合法测试。

本测试只验复核产物，不建模板库、不做模板匹配、
不改定位器和门限、不改 Task 6、不接自动扣牌、不进 Task 7。
"""
import hashlib
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

ROOT = Path(__file__).resolve().parents[1]
ALLOWED = {"CORRECT", "BOX_NEEDS_FIX", "LABEL_WRONG", "REVIEW"}
# Step 2A 时记录的原始文件 SHA-256（截图、原始 JSON、校验后 JSON）
EXPECTED_SHA = {
    "dataset/raw/photo-5.jpg": "b5f7056d94fcf93b9feae7fb21f9ea513b16bec074bd41187afce5aa4943fcab",
    "dataset/raw/photo_5.jpg": "e3baabc26fd9e74aa533c1090b7cf2a7b8d57d6cbf3f13f1160fe48b95ac1dcf",
    "dataset/raw/photo_1-2.jpg": "e8e6a9f5c098b527e8e70074855dba78a6f707d914e47b4e46e29e33305ec746",
    "dataset/vlm_annotations/raw/photo-5_raw.json": "c0af14165581c5b733779b82872932716041ebaddfcabd59eec3ebfdac9c4b3a",
    "dataset/vlm_annotations/raw/photo_1-2_raw.json": "acd7b8639a1d5a862bec3ed4b56c382e71b4183bb7918b6bcb6b3c9587bcf295",
    "dataset/vlm_annotations/raw/photo_5_raw.json": "cb820836fc1d4d402c77d438b7ddbea7b0d5f0ca04ecd9e2f7ca87665bef279d",
    "dataset/vlm_annotations/validated/photo-5_validated.json": "1bf5818c9c4f65963ce1b81e709e90b134cbf89f8578f6c0b1ffe561b69d6ed2",
    "dataset/vlm_annotations/validated/photo_1-2_validated.json": "64ad09e2df985e8b8bb0aeeb2b92cfbd343818161834ebfe2e96310973139f7a",
    "dataset/vlm_annotations/validated/photo_5_validated.json": "cd270a485977de8485e1200a781d34583b946a413e4cbaaddf33e6d7a4c3b218",
}


def _sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _checklist():
    return json.loads((ROOT / "output/review/step2a/review_checklist.json").read_text(encoding="utf-8"))


def _corrections():
    out = {}
    for p in sorted((ROOT / "dataset/vlm_annotations/review_corrections").glob("*_corrections.json")):
        d = json.loads(p.read_text(encoding="utf-8"))
        out[d["screenshot_id"]] = d["corrections"]
    return out


def test_original_files_unchanged():
    for rel, expected in EXPECTED_SHA.items():
        assert _sha(ROOT / rel) == expected, f"原始文件被修改：{rel}"


def test_checklist_status_legal_and_complete():
    c = _checklist()
    entries = c["positives"] + c["negatives"]
    assert len(c["positives"]) == 44
    assert len(c["negatives"]) == 20
    for e in entries:
        assert e["review_result"] in ALLOWED, f"状态非法：{e}"
        assert e["review_result"] is not None


def test_correction_records_complete():
    required = {"screenshot_id", "annotation_id", "original_bbox", "corrected_bbox",
                "original_label", "corrected_label", "correction_reason", "reviewer", "review_date"}
    corrs = _corrections()
    total = sum(len(v) for v in corrs.values())
    assert total == 44, f"正样本修正记录应为 44 条，实为 {total}"
    for image_id, recs in corrs.items():
        for r in recs:
            assert required.issubset(r.keys()), f"修正记录字段缺失：{r}"
            assert r["screenshot_id"] == image_id
            assert r["reviewer"] and r["review_date"]
            assert r["correction_reason"]
            assert len(r["original_bbox"]) == 4
            if r["review_result"] == "BOX_NEEDS_FIX":
                assert r["corrected_bbox"] is not None and len(r["corrected_bbox"]) == 4
            if r["review_result"] == "REVIEW":
                assert r["corrected_bbox"] is None


def test_corrected_coordinates_legal_and_match_original():
    val = {}
    for p in (ROOT / "dataset/vlm_annotations/validated").glob("*_validated.json"):
        d = json.loads(p.read_text(encoding="utf-8"))
        val[d["image_id"]] = {i["entity_id"]: i for i in d["instances"]}
    for image_id, recs in _corrections().items():
        for r in recs:
            orig = val[image_id][r["annotation_id"]]["glyph_bbox"]
            assert list(orig) == list(r["original_bbox"]), f"原始框与 validated 不一致：{r}"
            if r["corrected_bbox"]:
                x, y, w, h = r["corrected_bbox"]
                assert 0 <= x and 0 <= y and x + w <= 1179 and y + h <= 544
                assert 0 < w <= 100 and 0 < h <= 200


def test_joker_corrections_cover_full_strip():
    corrs = _corrections()
    jokers = [r for recs in corrs.values() for r in recs if r["original_label"].startswith(("大王", "小王"))]
    assert len(jokers) == 6
    for r in jokers:
        assert r["review_result"] == "BOX_NEEDS_FIX"
        assert r["corrected_bbox"][3] >= 130, f"大小王修正框高度不足：{r}"


def test_reviewed_overviews_exist():
    for image_id in ("photo-5", "photo_5", "photo_1-2"):
        p = ROOT / f"output/review/step2a/reviewed_overviews/{image_id}_reviewed_overview.png"
        assert p.exists() and p.stat().st_size > 0


def test_locator_version_unchanged():
    text = (ROOT / "vision/hand_locator.py").read_text(encoding="utf-8")
    assert 'LOCATOR_VERSION = "locator-v0.1.0"' in text
