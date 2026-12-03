"""Tests for same-aspect layout adaptation, coordinate mapping, and desktop UX enhancements."""
from __future__ import annotations

import os
from copy import deepcopy
from pathlib import Path

import cv2
import numpy as np
import pytest
from PySide6.QtCore import QMimeData, QPointF, Qt, QUrl
from PySide6.QtGui import QDragEnterEvent, QDropEvent, QImage
from PySide6.QtWidgets import QApplication, QFileDialog, QMessageBox

from dataset.synthetic import make_sheet
from display.main_window import MainWindow
from display.screenshot_preview import ScreenshotPreviewDialog, read_layout
from display.table_history import TableHistoryDialog
from display.table_review import TableReviewDialog
from state.counter import CardCounter
from vision.image_io import read_image, write_image
from vision.known_layout import KnownLayoutRecognizer, is_compatible_layout

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

RAW_DIR = Path(__file__).resolve().parents[1] / "dataset" / "raw"


def test_is_compatible_layout_and_strict_contract_preserved():
    assert is_compatible_layout(np.zeros((1179, 2556, 3), dtype=np.uint8))
    assert is_compatible_layout(np.zeros((544, 1179, 3), dtype=np.uint8))
    assert is_compatible_layout(np.zeros((886, 1920, 3), dtype=np.uint8))
    # Non-matching aspect ratio or too small or wrong dtype must stay rejected.
    assert not is_compatible_layout(np.zeros((540, 900, 3), dtype=np.uint8))
    assert not is_compatible_layout(np.zeros((164, 124, 3), dtype=np.uint8))
    assert not is_compatible_layout(np.zeros((184, 400, 3), dtype=np.uint8))
    assert not is_compatible_layout(np.zeros((544, 1179), dtype=np.uint8))
    assert not is_compatible_layout(np.zeros((544, 1179, 3), dtype=np.float32))

    # Original strict contract on recognize() must remain intact.
    with pytest.raises(ValueError, match="2556x1179"):
        KnownLayoutRecognizer().recognize(np.zeros((544, 1179, 3), dtype=np.uint8))

    with pytest.raises(ValueError, match="same-aspect-ratio"):
        KnownLayoutRecognizer().recognize_compatible(np.zeros((540, 900, 3), dtype=np.uint8))


def test_compatible_layout_maps_coordinates_into_source_image_bounds():
    photo7 = read_image(RAW_DIR / "photo_7.jpg")
    height, width = photo7.shape[:2]
    assert (height, width) == (544, 1179)

    reading = read_layout(photo7)
    assert reading is not None
    assert reading["normalized"] is True
    assert reading["source_size"] == [width, height]

    gx, gy, gw, gh = reading["table_guide"]
    assert 0 <= gx and 0 <= gy and gx + gw <= width and gy + gh <= height

    assert len(reading["hand"]) == 8
    for item in reading["hand"]:
        bx, by, bw, bh = item["box"]
        assert 0 <= bx and 0 <= by and bw >= 1 and bh >= 1
        assert bx + bw <= width and by + bh <= height

    table = reading["table"]
    assert table["status"] == "visible"
    assert table["cards"] == ["7", "7"]
    tx, ty, tw, th = table["box"]
    assert gx <= tx and gy <= ty and tx + tw <= gx + gw and ty + th <= gy + gh
    assert tw >= 8 and th >= 8

    for glyph in table["glyphs"]:
        bx, by, bw, bh = glyph["box"]
        assert 0 <= bx and 0 <= by and bx + bw <= width and by + bh <= height


def test_real_scaled_screenshot_normal_entry_preview_review_and_save_reopen(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    window = MainWindow(tmp_path / "out")

    photo7_path = RAW_DIR / "photo_7.jpg"
    photo8_path = RAW_DIR / "photo_8.jpg"
    monkeypatch.setattr(QFileDialog, "getOpenFileName", lambda *_: (str(photo7_path), ""))
    window._import_single()

    # Auto-switched to table review without any auto deduction.
    assert window.table_review_toggle.isChecked()
    assert window.recognition_button.isEnabled()
    assert window.counter.total_remaining() == 54
    assert "桌面事件待核实" in window.recognition_label.text()

    preview_checks = []

    def inspect_preview(dialog):
        assert dialog.reading["normalized"] is True
        assert "1179×544" in dialog.summary.text()
        assert len(dialog.canvas.boxes) == 10
        for bx, by, bw, bh in dialog.canvas.boxes:
            assert 0 <= bx and 0 <= by and bx + bw <= 1179 and by + bh <= 544
        preview_checks.append(True)
        return 0

    monkeypatch.setattr(ScreenshotPreviewDialog, "exec", inspect_preview)
    window.recognition_button.click()
    assert preview_checks == [True]

    # Confirm table play via TableReviewDialog on the 1179x544 screenshot.
    def confirm_table(dialog):
        assert dialog.cards.text() == "7 7"
        assert dialog.canvas.region is not None
        rx, ry, rw, rh = dialog.canvas.region
        gx, gy, gw, gh = dialog.canvas.guide
        assert gx <= rx and gy <= ry and rx + rw <= gx + gw and ry + rh <= gy + gh
        dialog.player.setCurrentIndex(dialog.player.findData("left"))
        dialog.turn.setValue(1)
        dialog.verified.setChecked(True)
        assert dialog.confirm_button.isEnabled()
        dialog.confirm_button.click()
        assert "已确认" in dialog.status.text()
        return 0

    monkeypatch.setattr(TableReviewDialog, "exec", confirm_table)
    window.table_review_button.click()
    assert window.counter.remaining["7"] == 2
    assert window.counter.total_remaining() == 52

    # Save and reopen session; history dialog must inspect the original scaled region cleanly.
    session_file = tmp_path / "session.json"
    monkeypatch.setattr(QFileDialog, "getSaveFileName", lambda *_: (str(session_file), ""))
    window.table_review_save.click()
    assert session_file.is_file()

    reopened = MainWindow(tmp_path / "out")
    reopened.table_review_toggle.click()
    monkeypatch.setattr(QFileDialog, "getOpenFileName", lambda *_: (str(session_file), ""))
    reopened.table_review_open.click()
    assert reopened.counter.to_dict() == window.counter.to_dict()

    # Import second frame photo_8.jpg and verify frame comparison runs cleanly.
    monkeypatch.setattr(QFileDialog, "getOpenFileName", lambda *_: (str(photo8_path), ""))
    reopened._import_single()
    comp_statuses = []

    def check_second_frame(dialog):
        assert dialog.comparison is not None
        comp_statuses.append(dialog.comparison["status"])
        return 0

    monkeypatch.setattr(TableReviewDialog, "exec", check_second_frame)
    reopened.table_review_button.click()
    assert comp_statuses == ["empty"]

    history_checked = []

    def check_history(dialog):
        assert dialog.items.count() == 1
        history_checked.append(dialog.items.item(0).text())
        return 0

    monkeypatch.setattr(TableHistoryDialog, "exec", check_history)
    reopened.table_history_button.click()
    assert history_checked == ["第 1 回合 · 左侧 · 7 7"]

    window.close()
    reopened.close()
    window.deleteLater()
    reopened.deleteLater()
    app.processEvents()


def test_clipboard_paste_and_drag_drop_use_importer_and_dedup(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    window = MainWindow(tmp_path / "out")

    sheet = make_sheet(["K"], tmp_path / "clip_src.png")
    qimg = QImage(str(sheet))
    assert not qimg.isNull()

    clipboard = QApplication.clipboard()
    clipboard.setImage(qimg)
    window._import_clipboard()
    assert window.counter.remaining["K"] == 3
    assert len(window.counter.seen_pixel_hashes) == 1
    assert (tmp_path / "out" / "imported").is_dir()

    # Pasting identical image again must trigger duplicate guard without deducting twice.
    info_msgs = []
    monkeypatch.setattr(QMessageBox, "information", lambda *args: info_msgs.append(args[1]))
    window._import_clipboard()
    assert window.counter.remaining["K"] == 3
    assert info_msgs == ["重复截图"]

    # Empty clipboard must leave state untouched and show helpful status.
    clipboard.clear()
    before = deepcopy(window.counter.to_dict())
    window._import_clipboard()
    assert window.counter.to_dict() == before
    assert "剪贴板" in window.status_label.text()

    # Drag & drop a folder + unsupported file extension check.
    drop_dir = tmp_path / "drop_batch"
    drop_dir.mkdir()
    make_sheet(["A"], drop_dir / "a.png")
    bad_file = tmp_path / "notes.txt"
    bad_file.write_text("not an image", encoding="utf-8")

    bad_mime = QMimeData()
    bad_mime.setUrls([QUrl.fromLocalFile(str(bad_file))])
    bad_drag = QDragEnterEvent(
        QPointF(10, 10).toPoint(), Qt.DropAction.CopyAction, bad_mime,
        Qt.MouseButton.LeftButton, Qt.KeyboardModifier.NoModifier,
    )
    window.dragEnterEvent(bad_drag)
    assert not bad_drag.isAccepted()

    good_mime = QMimeData()
    good_mime.setUrls([QUrl.fromLocalFile(str(drop_dir))])
    good_drag = QDragEnterEvent(
        QPointF(10, 10).toPoint(), Qt.DropAction.CopyAction, good_mime,
        Qt.MouseButton.LeftButton, Qt.KeyboardModifier.NoModifier,
    )
    window.dragEnterEvent(good_drag)
    assert good_drag.isAccepted()

    good_drop = QDropEvent(
        QPointF(10, 10), Qt.DropAction.CopyAction, good_mime,
        Qt.MouseButton.LeftButton, Qt.KeyboardModifier.NoModifier,
    )
    window.dropEvent(good_drop)
    assert good_drop.isAccepted()
    assert window.counter.remaining["A"] == 3
    clipboard.clear()
    window.close()
    window.deleteLater()
    app.processEvents()


def test_counter_right_click_undo_pin_and_bomb_rocket_hints(tmp_path):
    app = QApplication.instance() or QApplication([])
    window = MainWindow(tmp_path / "out")

    # Initial status shows 13 potential bombs and rocket available.
    assert "潜在炸弹 13 组" in window.status_label.text()
    assert "双王未出" in window.status_label.text()
    assert "大" in window.status_label.toolTip() or "双王" in window.status_label.toolTip()

    # Left click -1, right click +1, boundary guard at 4.
    window.count_buttons["2"].click()
    assert window.counter.remaining["2"] == 3
    assert "潜在炸弹 12 组" in window.status_label.text()

    window._on_count_right_clicked("2")
    assert window.counter.remaining["2"] == 4
    assert "潜在炸弹 13 组" in window.status_label.text()

    window._on_count_right_clicked("2")
    assert window.counter.remaining["2"] == 4
    assert "已达上限" in window.status_label.text()

    # Undo reverses manual right click, then manual left click, then set_remaining.
    window._undo_manual()
    assert window.counter.remaining["2"] == 3
    window._undo_manual()
    assert window.counter.remaining["2"] == 4

    window.counter.set_remaining("A", 1)
    window.refresh()
    assert window.counter.remaining["A"] == 1
    window._undo_manual()
    assert window.counter.remaining["A"] == 4

    # Rocket disappears when BJ is played.
    window.count_buttons["BJ"].click()
    assert "双王未出" not in window.status_label.text()
    window._undo_manual()
    assert "双王未出" in window.status_label.text()

    # Undo must never revert confirmed table_event or reset.
    counter = CardCounter()
    res = counter.apply_table_event(
        "r1:1:self", ["Q"],
        {"filename": "x.png", "sha256": "a" * 64, "pixel_sha256": "b" * 64},
    )
    assert res.deducted == ["Q"]
    assert counter.undo_last_manual() is None
    assert counter.remaining["Q"] == 3

    # Stay-on-top toggle updates window flag cleanly.
    assert not bool(window.windowFlags() & Qt.WindowType.WindowStaysOnTopHint)
    window.pin_checkbox.setChecked(True)
    assert bool(window.windowFlags() & Qt.WindowType.WindowStaysOnTopHint)
    window.pin_checkbox.setChecked(False)
    assert not bool(window.windowFlags() & Qt.WindowType.WindowStaysOnTopHint)

    window.close()
    window.deleteLater()
    app.processEvents()
