"""Corrected split annotation v1-split-corrected.0 tests.

Verifies the correction task without claiming visual accuracy from
tests alone: tests check structure, legality, preservation of old
files, REVIEW retention, and geometric consistency. Visual accuracy
is established by the enlarged images in corrected/, not by these
tests, and must not be described as such.
"""
import hashlib
import json
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[1]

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
    return hashlib.sha256(pathlib.Path(p).read_bytes()).hexdigest()


def _corrected():
    return json.loads(
        (ROOT / "output" / "review" / "step2a" / "corrected" / "review_checklist_corrected.json").read_text(
            encoding="utf-8"
        )
    )


def test_original_screenshots_raw_validated_unchanged():
    for rel, expected in EXPECTED_SHA.items():
        assert _sha(ROOT / rel) == expected, rel


def test_v1_split_not_overwritten():
    for img in ["photo-5", "photo_5", "photo_1-2"]:
        doc = json.loads(
            (ROOT / "dataset" / "vlm_annotations" / "v1_split" / f"{img}_split.json").read_text(
                encoding="utf-8"
            )
        )
        assert doc["version"] == "vlm-annotation-v1-split.0"
        cdoc = json.loads(
            (
                ROOT / "dataset" / "vlm_annotations" / "v1_split_corrected" / f"{img}_corrected.json"
            ).read_text(encoding="utf-8")
        )
        assert cdoc["version"] == "vlm-annotation-v1-split-corrected.0"


def test_corrected_structure_and_evidence():
    chk = _corrected()
    assert len(chk["positives"]) == 44
    for r in chk["positives"]:
        for k in [
            "screenshot_id", "annotation_id", "review_index", "zone", "rank",
            "old_glyph_bbox", "old_suit_bbox", "old_visible_bbox",
            "new_glyph_bbox", "new_suit_bbox", "new_visible_bbox", "evidence",
        ]:
            assert k in r, r
        assert r["evidence"], r
        if r["old_split_result"] == "REVIEW":
            assert r["new_glyph_bbox"] is None
            assert r["new_suit_bbox"] is None
            assert r["new_visible_bbox"] is None
            assert "upgrade_proposal" in r
        else:
            assert r["new_glyph_bbox"] is not None
            assert r["new_visible_bbox"] is not None
            vm = r["visible_measurement"]
            assert vm["measurement_type"] in ("observed", "estimated", "uncertain")
            assert isinstance(vm["is_overlapped"], bool)
            assert isinstance(vm["right_edge_visible"], bool)
            assert vm["measurement_note"]


def test_glyph_suit_disjoint_and_sizes():
    chk = _corrected()
    for r in chk["positives"]:
        if r["old_split_result"] == "REVIEW":
            continue
        if r["rank"] in ("大王", "小王"):
            assert r["new_suit_bbox"] is None
            assert r["new_glyph_bbox"][3] >= 120, r
            continue
        gx, gy, gw, gh = r["new_glyph_bbox"]
        sx, sy, sw, sh = r["new_suit_bbox"]
        assert gy + gh <= sy + 2, r  # graphics separated; 2px margin on both boxes may overlap by <=2px
        assert 20 <= gw <= 40 and 25 <= gh <= 50, r
        assert 15 <= sw <= 35 and 15 <= sh <= 35, r


def test_visible_geometry():
    chk = _corrected()
    for r in chk["positives"]:
        if r["old_split_result"] == "REVIEW":
            continue
        vx, vy, vw, vh = r["new_visible_bbox"]
        gx, gy, gw, gh = r["new_glyph_bbox"]
        assert vx <= gx, r
        assert gx + gw <= vx + vw + 10, r  # table 10 exception, <=10px
        assert vy <= gy and gy + gh <= vy + vh, r
        if r["new_suit_bbox"]:
            sx, sy, sw, sh = r["new_suit_bbox"]
            assert vy <= sy and sy + sh <= vy + vh, r


def test_review_retained_and_proposals():
    chk = _corrected()
    revs = [r for r in chk["positives"] if r["old_split_result"] == "REVIEW"]
    assert len(revs) == 6
    ids = {(r["screenshot_id"], r["review_index"]) for r in revs}
    assert ids == {
        ("photo-5", 17), ("photo_1-2", 7), ("photo_1-2", 15),
        ("photo_1-2", 18), ("photo_1-2", 19), ("photo_5", 8),
    }
    suggested = [r for r in revs if r["upgrade_proposal"]["suggested"]]
    assert len(suggested) == 5
    not_suggested = [r for r in revs if not r["upgrade_proposal"]["suggested"]]
    assert len(not_suggested) == 1
    assert (not_suggested[0]["screenshot_id"], not_suggested[0]["review_index"]) == ("photo_1-2", 19)


def test_photo_5_hand_eight_in_order():
    chk = _corrected()
    hand = [r for r in chk["positives"] if r["screenshot_id"] == "photo_5" and r["zone"] == "hand"]
    hand.sort(key=lambda x: x["review_index"])
    assert len(hand) == 8
    assert [r["rank"] for r in hand] == ["大王", "小王", "Q", "J", "J", "10", "8", "7"]
    assert [r["suit"] for r in hand] == ["none", "none", "heart", "club", "diamond", "club", "club", "diamond"]
    # Corrected glyph x must be increasing left to right (official or proposal)
    xs = []
    for r in hand:
        if r["new_glyph_bbox"]:
            xs.append(r["new_glyph_bbox"][0])
        else:
            xs.append(r["upgrade_proposal"]["candidate_glyph_bbox"][0])
    assert xs == sorted(xs), xs
    # #6 (10) corrected glyph must contain the 10 card, not the 8 card: its x must be < #7 glyph x and > #5 glyph x
    assert xs[5] < xs[6] < xs[7]


def test_no_template_library_or_locator_change():
    tmpl_dir = ROOT / "dataset" / "templates"
    if tmpl_dir.exists():
        assert list(tmpl_dir.glob("*.json")) == []
    text = (ROOT / "vision" / "hand_locator.py").read_text(encoding="utf-8")
    assert "0.1.0" in text
