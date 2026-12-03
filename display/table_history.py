"""已确认桌面事件及归档证据的只读查看。"""
from __future__ import annotations

from PySide6.QtCore import Qt
from PySide6.QtWidgets import QDialog, QDialogButtonBox, QLabel, QListWidget, QMessageBox, QVBoxLayout

from display.hand_preview import ArchivedSelectionDialog
from game_profiles.doudizhu import display_name


SEATS = {"self": "本方", "left": "左侧", "right": "右侧"}


def _event_title(event: dict) -> str:
    evidence = event["evidence"]
    ranks = " ".join(display_name(rank) for rank in event["deducted"])
    return f"第 {evidence['turn']} 回合 · {SEATS[evidence['player']]} · {ranks}"


class TableHistoryDialog(QDialog):
    def __init__(self, events, archives, parent=None):
        super().__init__(parent)
        self.setWindowTitle("已确认出牌")
        self.resize(460, 260)
        self.events = list(events)
        self.archives = {(item.src.name, item.sha256): item for item in archives}
        layout = QVBoxLayout(self)
        self.items = QListWidget()
        for event in self.events:
            self.items.addItem(_event_title(event))
        layout.addWidget(self.items)
        buttons = QDialogButtonBox(QDialogButtonBox.StandardButton.Close)
        buttons.button(QDialogButtonBox.StandardButton.Close).setText("关闭")
        buttons.rejected.connect(self.reject)
        self.view_button = buttons.addButton("查看原图证据", QDialogButtonBox.ButtonRole.ActionRole)
        self.view_button.clicked.connect(self._view)
        self.items.currentRowChanged.connect(lambda row: self.view_button.setEnabled(row >= 0))
        self.items.itemDoubleClicked.connect(self._view)
        self.view_button.setEnabled(False)
        if self.events:
            self.items.setCurrentRow(0)
        layout.addWidget(buttons)

    def _view(self):
        index = self.items.currentRow()
        if index < 0:
            return
        event = self.events[index]
        proof = event["evidence"]
        archive = self.archives.get((proof["filename"], proof["sha256"]))
        if archive is None:
            QMessageBox.warning(self, "证据不可用", "会话中没有对应的截图归档。")
            return
        try:
            dialog = ArchivedSelectionDialog(archive, self)
            x, y, w, h = proof["roi"]
            height, width = dialog._image.shape[:2]
            if (any(type(value) is not int for value in (x, y, w, h))
                    or min(x, y) < 0 or min(w, h) <= 0 or x + w > width or y + h > height):
                raise ValueError("存档选区不在原图内")
        except (OSError, TypeError, ValueError) as exc:
            QMessageBox.warning(self, "证据不可用", str(exc))
            return
        dialog.setWindowTitle("原图出牌证据")
        dialog.canvas.region = (x, y, w, h)
        dialog.canvas.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents)
        dialog.canvas.unsetCursor()
        summary = QLabel(f"{_event_title(event)} · 原图选区 {(x, y, w, h)}")
        summary.setTextFormat(Qt.TextFormat.PlainText)
        summary.setWordWrap(True)
        summary.setToolTip(event["event_id"])
        dialog.content.addWidget(summary)
        buttons = QDialogButtonBox(QDialogButtonBox.StandardButton.Close)
        buttons.button(QDialogButtonBox.StandardButton.Close).setText("关闭")
        buttons.rejected.connect(dialog.reject)
        dialog.content.addWidget(buttons)
        dialog.exec()
        dialog.deleteLater()
