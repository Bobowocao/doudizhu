"""截图导入：只做用户手动导入，不做后台录屏、不做自动截图。

- 单张 / 批量 / 文件夹三种入口，底层同一条路。
- 每张图算 SHA-256、复制一份到 output/imported/ 留档，
  并在 output/records.jsonl 追加一条导入记录。
- 导入本身不扣牌；扣牌由调用方拿识别结果走 CardCounter.apply，
  这样“导入”和“记牌”可以分开测试。
"""
from __future__ import annotations

import json
import shutil
from pathlib import Path

from tracking.dedup import bytes_sha256, file_sha256, pixel_sha256
from vision.image_io import decode_image

ALLOWED_EXTS = {".png", ".jpg", ".jpeg", ".bmp", ".webp"}


class ImportRecord:
    def __init__(self, src: Path, stored: Path, sha256: str):
        self.src = src
        self.stored = stored
        self.sha256 = sha256

    def read_verified_bytes(self) -> bytes:
        """读取与导入记录字节一致的归档副本。"""
        raw = self.stored.read_bytes()
        if bytes_sha256(raw) != self.sha256:
            raise ValueError("归档截图 SHA-256 与导入记录不一致")
        return raw

    def decoded_pixel_hash(self) -> str:
        return pixel_sha256(decode_image(self.read_verified_bytes(), source=self.stored))

    def to_dict(self) -> dict:
        return {"src": str(self.src), "stored": str(self.stored), "sha256": self.sha256}


class Importer:
    def __init__(self, output_dir: str | Path = "output"):
        self.output_dir = Path(output_dir)
        self.imported_dir = self.output_dir / "imported"
        self.records_path = self.output_dir / "records.jsonl"
        self.imported_dir.mkdir(parents=True, exist_ok=True)

    def _store(self, src: Path) -> ImportRecord:
        if not src.exists():
            raise FileNotFoundError(f"图片不存在: {src}")
        if src.suffix.lower() not in ALLOWED_EXTS:
            raise ValueError(f"不支持的图片格式: {src.suffix}（只支持 {sorted(ALLOWED_EXTS)}）")
        sha = file_sha256(src)
        stored = self.imported_dir / f"{sha[:12]}_{src.name}"
        if not stored.exists():
            shutil.copyfile(src, stored)
        rec = ImportRecord(src, stored, sha)
        with open(self.records_path, "a", encoding="utf-8") as f:
            f.write(json.dumps(rec.to_dict(), ensure_ascii=False) + "\n")
        return rec

    def recover_pixel_hashes(self, seen_hashes: set[str]) -> set[str]:
        """从旧牌局已见且仍可验证的归档补齐像素身份。"""
        if not seen_hashes or not self.imported_dir.is_dir():
            return set()
        prefixes = {stamp[:12] for stamp in seen_hashes}
        verified = set()
        pixels = set()
        for path in self.imported_dir.iterdir():
            if path.name.partition("_")[0] not in prefixes or not path.is_file():
                continue
            try:
                raw = path.read_bytes()
                stamp = bytes_sha256(raw)
                if stamp in seen_hashes and stamp not in verified:
                    pixels.add(pixel_sha256(decode_image(raw, source=path)))
                    verified.add(stamp)
            except (OSError, ValueError):
                continue
        return pixels

    def import_single(self, path: str | Path) -> ImportRecord:
        return self._store(Path(path))

    def import_batch(self, paths) -> list[ImportRecord]:
        return [self._store(Path(p)) for p in paths]

    def import_folder(self, folder: str | Path) -> list[ImportRecord]:
        folder = Path(folder)
        if not folder.is_dir():
            raise NotADirectoryError(f"不是文件夹: {folder}")
        files = sorted(p for p in folder.iterdir()
                       if p.is_file() and p.suffix.lower() in ALLOWED_EXTS)
        return [self._store(p) for p in files]
