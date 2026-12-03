"""命令行生成合成图：python tools/make_synthetic.py 大 2 A 10 3

默认输出到 dataset/synthetic/sheet.png，并在同目录写 manifest.json。
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from dataset.synthetic import make_sheet_with_manifest


def main(argv: list[str]) -> int:
    ranks = argv[1:] or ["大", "2", "A", "10", "3"]
    out_dir = Path(__file__).resolve().parents[1] / "dataset" / "synthetic"
    manifest = make_sheet_with_manifest(ranks, out_dir / "sheet.png")
    (out_dir / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"已生成: {manifest['image']}")
    print(f"点数: {manifest['ranks']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
