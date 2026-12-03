"""Export known_layout_v1.npz bit-exact for Swift and freeze Python vision vectors."""
from __future__ import annotations

import hashlib
import json
from pathlib import Path
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from game_profiles.doudizhu import normalize_rank
from vision.image_io import read_image
from vision.known_layout import TEMPLATES, VERSION, KnownLayoutRecognizer

IOS_RES_DIR = ROOT / "ios" / "DoudizhuCounter" / "Resources"
CONTRACT_DIR = ROOT / "contracts" / "cross_language_v1"
VALIDATION_JSON = ROOT / "output" / "hand_review_validation_20261106_01" / "validation_report.json"


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def export_all() -> dict:
    IOS_RES_DIR.mkdir(parents=True, exist_ok=True)
    CONTRACT_DIR.mkdir(parents=True, exist_ok=True)

    npz_bytes = TEMPLATES.read_bytes()
    with np.load(TEMPLATES, allow_pickle=False) as data:
        ranks = [str(r) for r in data["ranks"].tolist()]
        vectors = np.asarray(data["vectors"], dtype="<f4")

    if vectors.shape != (len(ranks), 1280) or not np.isfinite(vectors).all():
        raise ValueError("Invalid known_layout_v1.npz shape or non-finite values")

    bin_bytes = vectors.tobytes(order="C")
    bin_path = IOS_RES_DIR / "known_layout_v1.bin"
    bin_path.write_bytes(bin_bytes)

    meta = {
        "schema": "known-layout-bin-v1",
        "version": VERSION,
        "rows": int(vectors.shape[0]),
        "dim": int(vectors.shape[1]),
        "dtype": "float32_le",
        "ranks": ranks,
        "npz_sha256": _sha256_bytes(npz_bytes),
        "bin_sha256": _sha256_bytes(bin_bytes),
    }
    meta_path = IOS_RES_DIR / "known_layout_v1_meta.json"
    meta_path.write_text(json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    validation = json.loads(VALIDATION_JSON.read_text(encoding="utf-8"))
    recognizer = KnownLayoutRecognizer()
    cases = []
    for item in validation["items"]:
        fname = item["filename"]
        img_path = ROOT / "dataset" / "raw" / fname
        img_sha = _sha256_bytes(img_path.read_bytes())
        img = read_image(img_path)
        res = recognizer.recognize_compatible(img)
        cases.append({
            "filename": fname,
            "image_relative_path": f"dataset/raw/{fname}",
            "sha256": img_sha,
            "width": int(img.shape[1]),
            "height": int(img.shape[0]),
            "human_hand_ranks": [normalize_rank(r) for r in item["confirmed_ranks"]],
            "python_expected": {
                "hand_ranks": [g["rank"] for g in res["hand"]],
                "hand_boxes": [g["box"] for g in res["hand"]],
                "table_status": res["table"]["status"],
                "table_cards": list(res["table"]["cards"]),
                "table_guide": list(res["table_guide"]),
            },
        })

    vision_doc = {
        "schema": "cross-language-vision-vectors-v1",
        "recognizer_version": VERSION,
        "template_bin_sha256": meta["bin_sha256"],
        "cases": cases,
    }
    vectors_path = CONTRACT_DIR / "vision_vectors.json"
    vectors_path.write_text(json.dumps(vision_doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    return {
        "bin_path": str(bin_path),
        "bin_bytes": len(bin_bytes),
        "bin_sha256": meta["bin_sha256"],
        "meta_path": str(meta_path),
        "vectors_path": str(vectors_path),
        "cases_count": len(cases),
    }


if __name__ == "__main__":
    print(json.dumps(export_all(), ensure_ascii=False, indent=2))
