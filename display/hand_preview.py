"""显示同一归档截图上手工框选的手牌定位候选。"""
from __future__ import annotations

from collections.abc import Sequence

import cv2
from PySide6.QtCore import QPoint, QRectF, Qt, Signal
from PySide6.QtGui import QImage, QPainter, QPen, QPixmap
from PySide6.QtWidgets import QDialog, QDialogButtonBox, QLabel, QVBoxLayout, QWidget

from capture.importer import ImportRecord
from tools.experiment_hand_glyphs import locate_without_warm_overlays
from vision.image_io import decode_image


class HandSelectionCanvas(QWidget):
    selection_finished = Signal(object)

    def __init__(self, pixmap: QPixmap, image_width: int, image_height: int):
        super().__init__()
        self._pixmap = pixmap
        self._image_width = image_width
        self._image_height = image_height
        self._scale_x = pixmap.width() / image_width
        self._scale_y = pixmap.height() / image_height
        self._start: QPoint | None = None
        self._end: QPoint | None = None
        self.region: tuple[int, int, int, int] | None = None
        self.guide: tuple[int, int, int, int] | None = None
        self.boxes: list[tuple[int, int, int, int]] = []
        self.labels: list[str] = []
        self.setFixedSize(pixmap.size())
        self.setCursor(Qt.CursorShape.CrossCursor)
        self.setAccessibleName("归档截图，拖动框选手牌区域")

    def _point(self, event) -> QPoint:
        pos = event.position().toPoint()
        return QPoint(min(max(0, pos.x()), self.width()), min(max(0, pos.y()), self.height()))

    def mousePressEvent(self, event):
        if event.button() == Qt.MouseButton.LeftButton:
            self._start = self._point(event)
            self._end = self._start
            self.update()
        else:
            super().mousePressEvent(event)

    def mouseMoveEvent(self, event):
        if self._start is not None:
            self._end = self._point(event)
            self.update()
        else:
            super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event):
        if event.button() != Qt.MouseButton.LeftButton or self._start is None:
            super().mouseReleaseEvent(event)
            return
        end = self._point(event)
        left, right = sorted((self._start.x(), end.x()))
        top, bottom = sorted((self._start.y(), end.y()))
        self._start = self._end = None
        width, height = self.width(), self.height()
        x = left * self._image_width // width
        y = top * self._image_height // height
        x1 = (right * self._image_width + width - 1) // width
        y1 = (bottom * self._image_height + height - 1) // height
        self.selection_finished.emit((x, y, x1 - x, y1 - y) if left < right and top < bottom else None)

    def _scaled_rect(self, box: Sequence[int]) -> QRectF:
        x, y, w, h = box
        return QRectF(x * self._scale_x, y * self._scale_y, w * self._scale_x, h * self._scale_y)

    def paintEvent(self, event):
        with QPainter(self) as painter:
            painter.drawPixmap(0, 0, self._pixmap)
            if self.guide is not None:
                painter.setPen(QPen(Qt.GlobalColor.green, 1, Qt.PenStyle.DotLine))
                painter.drawRect(self._scaled_rect(self.guide))
            painter.setPen(QPen(Qt.GlobalColor.cyan, 2, Qt.PenStyle.DashLine))
            if self._start is not None and self._end is not None:
                painter.drawRect(QRectF(self._start, self._end).normalized())
            elif self.region is not None:
                painter.drawRect(self._scaled_rect(self.region))
                painter.setPen(QPen(Qt.GlobalColor.yellow, 2))
                for box in self.boxes:
                    painter.drawRect(self._scaled_rect(box))
                for box, label in zip(self.boxes, self.labels):
                    rect = self._scaled_rect(box)
                    painter.drawText(rect.topLeft() - QPoint(0, 3), label)


class ArchivedSelectionDialog(QDialog):
    def __init__(
        self, archive: ImportRecord, parent: QWidget | None = None, *, vertical_reserve: int = 150,
    ):
        super().__init__(parent)
        self._image = decode_image(archive.read_verified_bytes(), source=archive.stored)

        height, width = self._image.shape[:2]
        image = QImage(self._image.data, width, height, self._image.strides[0], QImage.Format.Format_BGR888)
        pixmap = QPixmap.fromImage(image)
        screen = self.screen().availableGeometry()
        pixmap = pixmap.scaled(
            max(1, min(width, 1040, screen.width() - 70)),
            max(1, min(height, 550, screen.height() - vertical_reserve)),
            Qt.AspectRatioMode.KeepAspectRatio, Qt.TransformationMode.SmoothTransformation,
        )
        self.content = layout = QVBoxLayout(self)
        source = QLabel(f"{archive.src.name} · SHA-256 {archive.sha256[:12]}")
        source.setTextFormat(Qt.TextFormat.PlainText)
        source.setToolTip(f"{archive.stored}\nSHA-256 {archive.sha256}")
        layout.addWidget(source)
        self.canvas = HandSelectionCanvas(pixmap, width, height)
        layout.addWidget(self.canvas, alignment=Qt.AlignmentFlag.AlignHCenter)


class HandPreviewDialog(ArchivedSelectionDialog):
    def __init__(self, archive: ImportRecord, parent: QWidget | None = None):
        super().__init__(archive, parent)
        self.setWindowTitle("手牌定位预览（只读）")
        layout = self.content
        self.canvas.selection_finished.connect(self._update_candidates)
        self.status = QLabel("拖动框选本地手牌区。青色框为选区，黄色框为字形候选。")
        self.status.setWordWrap(True)
        layout.addWidget(self.status)
        close = QDialogButtonBox(QDialogButtonBox.StandardButton.Close)
        close.button(QDialogButtonBox.StandardButton.Close).setText("关闭")
        close.rejected.connect(self.reject)
        layout.addWidget(close)

    def _update_candidates(self, box: tuple[int, int, int, int] | None):
        self.canvas.region = box
        self.canvas.boxes = []
        if box is None or min(box[2:]) < 24:
            self.status.setText("选区太小，请重新框选手牌区。")
        else:
            x, y, w, h = box
            try:
                result = locate_without_warm_overlays(self._image[y:y+h, x:x+w])
            except (ValueError, cv2.error):
                self.status.setText(f"选区 {box} 无法定位，请重新框选。")
            else:
                self.canvas.boxes = [
                    (x + bx, y + by, bw, bh)
                    for bx, by, bw, bh in (candidate["box"] for candidate in result["candidates"])
                ]
                if self.canvas.boxes:
                    self.status.setText(f"手牌区 {box} · 字形候选 {len(self.canvas.boxes)} 个")
                else:
                    self.status.setText(f"手牌区 {box} · 未找到字形候选")
        self.canvas.update()
