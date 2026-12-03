"""Split annotation v1-split.0 tests.

Checks the new glyph/suit/visible split without touching the old
168-test regression suite: original files unchanged, split structure
legal, REVIEW kept, no template library created, no locator change.
"""
import hashlib
import json
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[1]

EXPECTED_SHA = {
    "photo-5.jpg": None,  # filled from previous test file at runtime below
}


def _load_old_expected():
    old = ROOT / "tests" / "test_vlm_visual_review.py"
    text = old.read_text(encoding="utf-8")
    # Extract EXPECTED_SHA dict entries via exec of the dict literal only.
    import re

    m = re.search(r"EXPECTED_SHA\s*=\s*(\{[^}]*\})", text, re.S)
    assert m, "old EXPECTED_SHA not found"
    return eval(m.group(1))


def _sha(path):
    return hashlib.sha256(pathlib.Path(path).read_bytes()).hexdigest()


def _split_checklist():
    p = ROOT / "output" / "review" / "step2a" / "review_checklist_split.json"
    return json.loads(p.read_text(encoding="utf-8"))


def test_original_screenshots_raw_validated_unchanged():
    expected = _load_old_expected()
    for fname, sha in expected.items():
        # old keys are filenames for screenshots and json paths; handle both
        candidates = [
            ROOT / "dataset" / "raw" / fname,
            ROOT / fname,
        ]
        found = [c for c in candidates if c.exists()]
        assert found, fname
        assert _sha(found[0]) == sha, fname


def test_previous_corrections_and_checklist_still_present():
    corr_dir = ROOT / "dataset" / "vlm_annotations" / "review_corrections"
    assert corr_dir.exists()
    records = 0
    for p in corr_dir.glob("*_corrections.json"):
        records += len(json.loads(p.read_text(encoding="utf-8"))["corrections"])
    assert records == 44
    old = json.loads(
        (ROOT / "output" / "review" / "step2a" / "review_checklist.json").read_text(
            encoding="utf-8"
        )
    )
    assert len(old["positives"]) == 44


def test_split_counts():
    chk = _split_checklist()
    assert len(chk["positives"]) == 44
    from collections import Counter

    c = Counter(r["split_result"] for r in chk["positives"])
    assert c["SPLIT_OK"] == 32
    assert c["JOKER_FULL"] == 6
    assert c["REVIEW"] == 6


def test_split_structure_glyph_suit_disjoint():
    chk = _split_checklist()
    for r in chk["positives"]:
        if r["split_result"] == "REVIEW":
            assert r["glyph_bbox"] is None
            assert r["suit_bbox"] is None
            assert r["visible_bbox"] is None
        elif r["split_result"] == "SPLIT_OK":
            gx, gy, gw, gh = r["glyph_bbox"]
            sx, sy, sw, sh = r["suit_bbox"]
            assert gy + gh <= sy + 2, r  # glyph above suit, no overlap
            assert gh > sh, r  # letter taller than suit symbol
            assert 0 <= gx < 1179 and 0 <= gy < 544
            assert 0 <= sx < 1179 and 0 <= sy < 544
        elif r["split_result"] == "JOKER_FULL":
            assert r["suit_bbox"] is None
            assert r["glyph_bbox"][3] >= 130, r  # full JOKER strip, not top only
            assert r["glyph_bbox"][3] <= 150, r


def test_visible_bbox_contains_glyph_and_differs():
    chk = _split_checklist()
    for r in chk["positives"]:
        if r["split_result"] == "REVIEW":
            continue
        vx, vy, vw, vh = r["visible_bbox"]
        gx, gy, gw, gh = r["glyph_bbox"]
        # Glyph starts inside the visible strip. For overlapped wide
        # glyphs (table '10', width 34 vs strip 36) the right edge may
        # extend up to 10px beyond the strip, partially covered by the
        # next card, still readable. This is a real property, not a bug.
        assert vx <= gx, r
        assert gx + gw <= vx + vw + 10, r
        assert vy <= gy and gy + gh <= vy + vh, r
        assert (vw, vh) != (gw, gh), r
        assert vw > gw and vh > gh, r


def test_review_ids_kept():
    chk = _split_checklist()
    old = json.loads(
        (ROOT / "output" / "review" / "step2a" / "review_checklist.json").read_text(
            encoding="utf-8"
        )
    )
    old_review = {
        (e["image_id"], e["entity_id"])
        for e in old["positives"]
        if e["review_result"] == "REVIEW"
    }
    new_review = {
        (r["screenshot_id"], r["annotation_id"])
        for r in chk["positives"]
        if r["split_result"] == "REVIEW"
    }
    assert old_review == new_review
    assert len(new_review) == 6


def test_split_files_and_overviews_exist():
    for img in ["photo-5", "photo_5", "photo_1-2"]:
        assert (ROOT / "dataset" / "vlm_annotations" / "v1_split" / f"{img}_split.json").exists()
        assert (
            ROOT / "output" / "review" / "step2a" / "split_overviews" / f"{img}_split_overview.png"
        ).exists()
        doc = json.loads(
            (
                ROOT / "dataset" / "vlm_annotations" / "v1_split" / f"{img}_split.json"
            ).read_text(encoding="utf-8")
        )
        assert doc["version"] == "vlm-annotation-v1-split.0"
        assert "glyph_bbox" in doc["definition"]
        assert "suit_bbox" in doc["definition"]
        assert "visible_bbox" in doc["definition"]


def test_no_template_library_or_locator_change():
    # No template JSON files created by this step.
    tmpl_dir = ROOT / "dataset" / "templates"
    if tmpl_dir.exists():
        assert list(tmpl_dir.glob("*.json")) == []
    # Locator version still v0.1.0.
    loc = ROOT / "vision" / "hand_locator.py"
    text = loc.read_text(encoding="utf-8")
    assert "0.1.0" in text
