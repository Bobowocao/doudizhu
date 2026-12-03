import json
import os
from copy import deepcopy

import numpy as np
from PIL import Image, PngImagePlugin
from PySide6.QtWidgets import QApplication, QFileDialog, QMessageBox

from capture.importer import ImportRecord
from dataset.synthetic import make_sheet
from display.main_window import MainWindow
from models.base import CardDetection
from state.counter import CardCounter, Detection
from tracking.dedup import file_sha256, pixel_sha256
from vision.image_io import read_image, write_image

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")


def metadata_variant(path, destination, tag):
    with Image.open(path) as image:
        metadata = PngImagePlugin.PngInfo()
        metadata.add_text("audit", tag)
        image.save(destination, pnginfo=metadata)
    assert file_sha256(path) != file_sha256(destination)
    np.testing.assert_array_equal(read_image(path), read_image(destination))
    return destination


def import_single(window, path, monkeypatch):
    monkeypatch.setattr(QFileDialog, "getOpenFileName", lambda *args: (str(path), ""))
    window._import_single()


def test_metadata_and_byte_duplicates_across_all_import_routes(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    original = make_sheet(["K"], tmp_path / "原图.png")
    byte_alias = tmp_path / "别名.png"
    byte_alias.write_bytes(original.read_bytes())
    batch_alias = metadata_variant(original, tmp_path / "批量.png", "batch")
    folder = tmp_path / "folder"
    folder.mkdir()
    folder_alias = metadata_variant(original, folder / "文件夹.png", "folder")

    window = MainWindow(tmp_path / "out")
    notice, recognized, decoded = [], [], []
    real_recognize = window.recognizer.recognize
    read_pixels = ImportRecord.decoded_pixel_hash

    def recognize(path):
        recognized.append(path)
        return real_recognize(path)

    def hash_pixels(record):
        decoded.append(record.src.name)
        return read_pixels(record)

    monkeypatch.setattr(window.recognizer, "recognize", recognize)
    monkeypatch.setattr(ImportRecord, "decoded_pixel_hash", hash_pixels)
    monkeypatch.setattr(QMessageBox, "information", lambda *args: notice.append(args[1]))
    import_single(window, original, monkeypatch)
    before = deepcopy(window.counter.to_dict())
    assert before["remaining"]["K"] == 3
    assert len(before["seen_pixel_hashes"]) == 1

    monkeypatch.setattr(QFileDialog, "getOpenFileNames", lambda *args: ([str(byte_alias), str(batch_alias)], ""))
    window._import_batch()
    monkeypatch.setattr(QFileDialog, "getExistingDirectory", lambda *args: str(folder))
    window._import_folder()
    assert window.counter.to_dict() == before
    assert len(recognized) == 1 and len(notice) == 3
    assert decoded == [original.name, batch_alias.name, folder_alias.name]
    assert window._preview_archive.src == folder_alias
    records = [json.loads(row) for row in window.importer.records_path.read_text(encoding="utf-8").splitlines()]
    assert len(records) == 4

    shifted = read_image(original)
    shifted[0, 0, 0] ^= 1
    distinct = write_image(tmp_path / "一像素不同.png", shifted)
    import_single(window, distinct, monkeypatch)
    assert len(recognized) == 2 and window.counter.remaining["K"] == 2
    assert len(window.counter.seen_pixel_hashes) == 2
    window.close()


def test_pixel_duplicate_cannot_enqueue_again_after_manual_confirmation_or_cross_reset(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    original = make_sheet(["Q"], tmp_path / "pending.png")
    alias = metadata_variant(original, tmp_path / "pending-copy.png", "pending")
    window = MainWindow(tmp_path / "out")
    monkeypatch.setattr(window.recognizer, "recognize", lambda path: [CardDetection("Q", 0.25)])
    monkeypatch.setattr(QMessageBox, "information", lambda *args: None)
    import_single(window, original, monkeypatch)
    before = deepcopy(window.counter.to_dict())
    assert len(before["pending"]) == 1 and before["remaining"]["Q"] == 4
    import_single(window, alias, monkeypatch)
    assert window.counter.to_dict() == before

    window._confirm_pending_item(window.pending_list.item(0))
    after = deepcopy(window.counter.to_dict())
    assert not after["pending"] and after["remaining"]["Q"] == 3
    import_single(window, alias, monkeypatch)
    assert window.counter.to_dict() == after

    monkeypatch.setattr(QMessageBox, "question", lambda *args: QMessageBox.StandardButton.Yes)
    window._reset()
    assert not window.counter.seen_hashes and not window.counter.seen_pixel_hashes
    import_single(window, alias, monkeypatch)
    assert len(window.counter.pending) == 1 and window.counter.remaining["Q"] == 4
    window.close()


def test_legacy_state_can_restore_pixels_from_verified_archive(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    original = make_sheet(["K"], tmp_path / "original.png")
    alias = metadata_variant(original, tmp_path / "new-copy.png", "storage")
    window = MainWindow(tmp_path / "out")
    archived = window.importer.import_single(original)
    counter = CardCounter()
    counter.apply([Detection("K", 0.95), Detection("Q", 0.25)], source=original.name, image_hash=archived.sha256)
    legacy = counter.to_dict()
    del legacy["seen_pixel_hashes"]
    old_save = tmp_path / "legacy.json"
    old_save.write_text(json.dumps(legacy), encoding="utf-8")

    fallback = CardCounter.load(old_save)
    assert fallback.has_seen(image_hash=archived.sha256) and not fallback.seen_pixel_hashes
    window.counter = CardCounter.load(old_save, recover_pixel_hashes=window.importer.recover_pixel_hashes)
    before = deepcopy(window.counter.to_dict())
    assert {k: v for k, v in before.items() if k != "seen_pixel_hashes"} == legacy
    assert before["seen_pixel_hashes"] == [archived.decoded_pixel_hash()]
    monkeypatch.setattr(QMessageBox, "information", lambda *args: None)
    import_single(window, alias, monkeypatch)
    assert window.counter.to_dict() == before

    new_save = window.counter.save(tmp_path / "current.json")
    assert CardCounter.load(new_save).to_dict() == before
    archived.stored.write_bytes(alias.read_bytes())
    restored_with_bad_archive = CardCounter.load(old_save, recover_pixel_hashes=window.importer.recover_pixel_hashes)
    assert restored_with_bad_archive.to_dict() == fallback.to_dict()
    window.close()


def test_invalid_archive_does_not_change_counter_state(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    corrupt = tmp_path / "corrupt.png"
    corrupt.write_bytes(b"not an image")
    window = MainWindow(tmp_path / "out")
    before = deepcopy(window.counter.to_dict())
    warnings = []
    monkeypatch.setattr(QMessageBox, "warning", lambda *args: warnings.append(args[-1]))
    import_single(window, corrupt, monkeypatch)
    assert len(warnings) == 1 and "无法解码" in warnings[0]
    assert window.counter.to_dict() == before
    window.close()


def test_pixel_digest_encodes_dimensions_and_logical_row_order():
    image = np.arange(18, dtype=np.uint8).reshape(2, 3, 3)
    assert pixel_sha256(image) == pixel_sha256(np.asfortranarray(image))
    assert pixel_sha256(image) != pixel_sha256(image.reshape(3, 2, 3))
