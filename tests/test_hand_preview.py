from copy import deepcopy

import cv2
import numpy as np
from PySide6.QtCore import QPoint, Qt
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication, QFileDialog, QMessageBox

from display.hand_preview import HandPreviewDialog
from display.main_window import MainWindow
from vision.image_io import write_image


def import_through_dialog(window, filename, monkeypatch):
    monkeypatch.setattr(QFileDialog, "getOpenFileName", lambda *args: (str(filename), ""))
    window._import_single()


def test_preview_is_opt_in_and_reads_archive_with_no_state_changes(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    image = np.full((180, 300, 3), 225, dtype=np.uint8)
    cv2.rectangle(image, (52, 18), (65, 50), (20, 20, 20), -1)
    path = write_image(tmp_path / "手牌.png", image)
    off = MainWindow(tmp_path / "off")
    window = MainWindow(tmp_path / "on")
    assert not window.hand_preview_toggle.isChecked() and window.hand_preview_button.isHidden()
    window.hand_preview_toggle.click()
    assert not window.hand_preview_button.isEnabled()
    import_through_dialog(off, path, monkeypatch)
    import_through_dialog(window, path, monkeypatch)
    before = deepcopy(window.counter.to_dict())
    assert before == off.counter.to_dict() and window.hand_preview_button.isEnabled()

    runs = []

    def exercise(dialog):
        dialog.show()
        app.processEvents()
        QTest.mousePress(dialog.canvas, Qt.MouseButton.LeftButton, pos=QPoint(290, 170))
        QTest.mouseMove(dialog.canvas, QPoint(4, 3))
        QTest.mouseRelease(dialog.canvas, Qt.MouseButton.LeftButton, pos=QPoint(4, 3))
        assert dialog.canvas.region == (4, 3, 286, 167)
        assert dialog.canvas.boxes == [(52, 18, 14, 33)]
        assert "1 个" in dialog.status.text()
        dialog._update_candidates((10, 10, 10, 10))
        assert not dialog.canvas.boxes and "选区太小" in dialog.status.text()
        dialog._update_candidates((160, 10, 125, 150))
        assert not dialog.canvas.boxes and "未找到" in dialog.status.text()
        runs.append(True)
        dialog.close()
        return 0

    monkeypatch.setattr(HandPreviewDialog, "exec", exercise)
    path.unlink()  # Preview must still use the already imported archive.
    window.hand_preview_button.click()
    window.hand_preview_toggle.click()
    assert window.hand_preview_button.isHidden()
    window._open_hand_preview()
    window.hand_preview_toggle.click()
    window.hand_preview_button.click()
    assert runs == [True, True] and window.counter.to_dict() == before
    monkeypatch.setattr(QMessageBox, "question", lambda *args: QMessageBox.StandardButton.Yes)
    window._reset()
    assert not window.hand_preview_button.isEnabled() and window._preview_archive is None
    window.close()
    off.close()


def test_modified_archive_fails_preview_without_advancing_state(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    image = np.full((180, 300, 3), 40, dtype=np.uint8)
    path = write_image(tmp_path / "original.png", image)
    window = MainWindow(tmp_path / "out")
    import_through_dialog(window, path, monkeypatch)
    before = deepcopy(window.counter.to_dict())
    record = window._preview_archive
    assert record is not None
    record.stored.write_bytes(b"changed image")
    warnings = []
    monkeypatch.setattr(QMessageBox, "warning", lambda *args: warnings.append(args[-1]))
    window.hand_preview_toggle.click()
    window.hand_preview_button.click()
    assert len(warnings) == 1 and "SHA-256" in warnings[0]
    assert window.counter.to_dict() == before
    window.close()
