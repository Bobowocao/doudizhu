import json
from copy import deepcopy
import os

import numpy as np
from PySide6.QtWidgets import QApplication, QFileDialog, QMessageBox, QPushButton

from dataset.synthetic import make_sheet
from display.hand_preview import ArchivedSelectionDialog
from display.main_window import MainWindow
from display.table_history import TableHistoryDialog
from display.table_review import TableReviewDialog
from state.counter import CardCounter
from vision.image_io import write_image

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")


def single(window, path, monkeypatch):
    monkeypatch.setattr(QFileDialog, "getOpenFileName", lambda *_: (str(path), ""))
    window._import_single()


def review(window, callback, monkeypatch):
    def execute(dialog):
        callback(dialog)
        return 0
    monkeypatch.setattr(TableReviewDialog, "exec", execute)
    window.table_review_button.click()


def enter(dialog, cards="K", turn=1, seat=1):
    x, y, _, _ = dialog.canvas.guide
    dialog.canvas.selection_finished.emit((x+2, y+2, 35, 28))
    dialog.cards.setText(cards)
    dialog.turn.setValue(turn)
    dialog.player.setCurrentIndex(seat)
    dialog.verified.setChecked(True)
    assert dialog.confirm_button.isEnabled()


def test_default_import_uses_legacy_and_locks_mode_until_reset(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    window = MainWindow(tmp_path / "out")
    assert not window.table_review_toggle.isChecked() and window.table_review_button.isHidden()
    single(window, make_sheet(["K"], tmp_path / "legacy.png"), monkeypatch)
    assert window.counter.remaining["K"] == 3
    assert not window.table_review_toggle.isEnabled()
    assert window.table_review_images.count() == 0
    monkeypatch.setattr(QMessageBox, "question", lambda *_: QMessageBox.StandardButton.Yes)
    window._reset()
    assert window.table_review_toggle.isEnabled()
    window.close()


def test_review_cancel_missing_identity_and_wrong_region_keep_counter_unchanged(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    window = MainWindow(tmp_path / "out")
    window.table_review_toggle.click()
    monkeypatch.setattr(window.recognizer, "recognize", lambda *_: (_ for _ in ()).throw(AssertionError("legacy lane")))
    a = write_image(tmp_path / "new.png", np.full((540, 900, 3), 110, dtype=np.uint8))
    before = deepcopy(window.counter.to_dict())
    single(window, a, monkeypatch)
    assert before == window.counter.to_dict()
    assert not window.table_review_toggle.isEnabled()

    def dialog_case(dialog):
        assert not dialog.confirm_button.isEnabled()
        dialog.canvas.selection_finished.emit((100, 430, 90, 60))
        assert not dialog.confirm_button.isEnabled()
        enter(dialog)
        dialog.reject()

    review(window, dialog_case, monkeypatch)
    assert window.counter.to_dict() == before
    window.close()


def test_review_failed_retry_and_two_frames_only_deduct_once(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    window = MainWindow(tmp_path / "out")
    window.table_review_toggle.click()
    images = [write_image(tmp_path / f"frame-{i}.png", np.full((540, 900, 3), 110+i, dtype=np.uint8)) for i in range(3)]
    monkeypatch.setattr(QFileDialog, "getOpenFileNames", lambda *_: ([str(shot) for shot in images], ""))
    window._import_batch()
    assert window.table_review_images.count() == 3 and window.counter.total_remaining() == 54
    window.table_review_images.setCurrentIndex(0)

    def fail_and_retry(dialog):
        enter(dialog, "A Q Q Q Q Q")
        original = deepcopy(window.counter.to_dict())
        dialog.confirm_button.click()
        assert "不足" in dialog.status.text() and window.counter.to_dict() == original
        enter(dialog, "Q")
        dialog.confirm_button.click()
        assert "已确认" in dialog.status.text()

    review(window, fail_and_retry, monkeypatch)
    after = deepcopy(window.counter.to_dict())
    event = after["history"][-1]
    assert after["remaining"]["A"] == 4 and after["remaining"]["Q"] == 3
    assert event["evidence"]["roi"] == [335, 132, 35, 28]
    assert event["evidence"]["filename"] == images[0].name
    assert not after["pending"] and not after["seen_hashes"]

    def duplicate(dialog):
        enter(dialog, "Q")
        dialog.confirm_button.click()
        assert "重复" in dialog.status.text()

    window.table_review_images.setCurrentIndex(1)
    review(window, duplicate, monkeypatch)
    assert window.counter.to_dict() == after

    def conflicting(dialog):
        enter(dialog, "Q", seat=2)
        dialog.confirm_button.click()
        assert "冲突" in dialog.status.text()

    window.table_review_images.setCurrentIndex(2)
    review(window, conflicting, monkeypatch)
    assert window.counter.to_dict() == after
    loaded = CardCounter.load(window.counter.save(tmp_path / "saved.json"))
    assert loaded.apply_table_event(event["event_id"], ["Q"], event["evidence"]).duplicate
    assert loaded.to_dict() == after
    window.close()


def test_review_session_save_reopen_preserves_turn_frame_aliases_and_state(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    original = MainWindow(tmp_path / "out")
    original.table_review_toggle.click()
    first = write_image(tmp_path / "first.png", np.full((540, 900, 3), 110, dtype=np.uint8))
    alias = write_image(tmp_path / "later-frame.png", np.full((540, 900, 3), 111, dtype=np.uint8))
    for image in (first, alias):
        single(original, image, monkeypatch)
        review(original, lambda d: (enter(d, "Q"), d.confirm_button.click()), monkeypatch)
    before = deepcopy(original.counter.to_dict())
    assert before["remaining"]["Q"] == 3
    session = tmp_path / "session.json"
    monkeypatch.setattr(QFileDialog, "getSaveFileName", lambda *_: (str(session), ""))
    original.table_review_save.click()
    assert session.is_file()

    reopened = MainWindow(tmp_path / "out")
    reopened.table_review_toggle.click()
    monkeypatch.setattr(QFileDialog, "getOpenFileName", lambda *_: (str(session), ""))
    reopened.table_review_open.click()
    assert reopened.table_review_images.count() == 2 and reopened.counter.to_dict() == before
    assert not reopened.table_review_open.isEnabled()
    review(reopened, lambda d: (enter(d, "Q"), d.confirm_button.click()), monkeypatch)
    assert reopened.counter.to_dict() == before

    def reused_frame(dialog):
        enter(dialog, "Q", turn=2)
        dialog.confirm_button.click()
        assert "不同回合" in dialog.status.text()

    review(reopened, reused_frame, monkeypatch)
    assert reopened.counter.to_dict() == before
    original.close()
    reopened.close()


def test_invalid_session_does_not_replace_current_state(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    window = MainWindow(tmp_path / "out")
    window.table_review_toggle.click()
    bad = tmp_path / "malformed.json"
    bad.write_text(json.dumps({"format": "table-review-v1", "counter": {}}), encoding="utf-8")
    warnings = []
    monkeypatch.setattr(QMessageBox, "warning", lambda *args: warnings.append(args[1]))
    monkeypatch.setattr(QFileDialog, "getOpenFileName", lambda *_: (str(bad), ""))
    before = deepcopy(window.counter.to_dict())
    window.table_review_open.click()
    assert warnings == ["打开复核失败"]
    assert window.counter.to_dict() == before and not window.table_review_images.count()
    window.close()

def test_incomplete_draft_survives_reopen_and_requires_new_verification(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    first = MainWindow(tmp_path / "out")
    first.table_review_toggle.click()
    image = write_image(tmp_path / "draft.png", np.full((540, 900, 3), 110, dtype=np.uint8))
    single(first, image, monkeypatch)
    before = deepcopy(first.counter.to_dict())

    def save_partial(dialog):
        x, y, _, _ = dialog.canvas.guide
        dialog.canvas.selection_finished.emit((x+2, y+2, 35, 28))
        dialog.player.setCurrentIndex(1)
        dialog.cards.setText("Q")
        assert not dialog.confirm_button.isEnabled()
        button = next(b for b in dialog.findChildren(QPushButton) if b.text() == "暂存待复核")
        button.click()
        assert "未扣牌" in dialog.status.text()
        dialog.cards.setText("K")  # Unstored edits are cancelled when closing.
        dialog.reject()

    review(first, save_partial, monkeypatch)
    assert first.counter.to_dict() == before
    assert len(first._table_drafts) == 1 and "待桌面复核 1 张" in first.status_label.text()
    path = tmp_path / "draft-session.json"
    monkeypatch.setattr(QFileDialog, "getSaveFileName", lambda *_: (str(path), ""))
    first.table_review_save.click()

    reopened = MainWindow(tmp_path / "out")
    reopened.table_review_toggle.click()
    monkeypatch.setattr(QFileDialog, "getOpenFileName", lambda *_: (str(path), ""))
    reopened.table_review_open.click()
    assert reopened.counter.to_dict() == before and len(reopened._table_drafts) == 1

    def finish(dialog):
        assert dialog.cards.text() == "Q" and dialog.player.currentData() == "self"
        assert dialog.turn.value() == 0 and not dialog.verified.isChecked()
        assert not dialog.confirm_button.isEnabled()
        dialog.turn.setValue(1)
        dialog.verified.setChecked(True)
        dialog.confirm_button.click()
        assert "已确认" in dialog.status.text()

    review(reopened, finish, monkeypatch)
    assert reopened.counter.remaining["Q"] == 3
    assert reopened.counter.remaining["K"] == 4
    assert not reopened._table_drafts
    first.close()
    reopened.close()

def test_confirmed_history_opens_exact_original_region_read_only(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    window = MainWindow(tmp_path / "out")
    window.table_review_toggle.click()
    source = write_image(tmp_path / "trace.png", np.full((540, 900, 3), 110, dtype=np.uint8))
    single(window, source, monkeypatch)
    assert not window.table_history_button.isEnabled()
    review(window, lambda d: (enter(d, "Q"), d.confirm_button.click()), monkeypatch)
    before = deepcopy(window.counter.to_dict())
    assert window.table_history_button.isEnabled()
    opened = []

    def show_evidence(dialog):
        opened.append(dialog.canvas.region)
        assert dialog.windowTitle() == "原图出牌证据"
        return 0

    def show_history(dialog):
        assert dialog.items.count() == 1
        assert dialog.items.item(0).text() == "第 1 回合 · 本方 · Q"
        dialog.view_button.click()
        return 0

    monkeypatch.setattr(ArchivedSelectionDialog, "exec", show_evidence)
    monkeypatch.setattr(TableHistoryDialog, "exec", show_history)
    window.table_history_button.click()
    assert opened == [tuple(before["history"][-1]["evidence"]["roi"])]
    assert window.counter.to_dict() == before

    archive = window.table_review_images.itemData(0)
    archive.stored.write_bytes(b"tampered")
    warnings = []
    monkeypatch.setattr(QMessageBox, "warning", lambda *args: warnings.append(args[1]))
    window.table_history_button.click()
    assert len(opened) == 1 and warnings == ["证据不可用"]
    assert window.counter.to_dict() == before
    window.close()