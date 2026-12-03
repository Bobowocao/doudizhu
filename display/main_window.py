"""PySide6 记牌器主界面。

风格：深色半透明烟灰/石墨灰，不用纯黑；小巧紧凑。
布局：15 列 × 2 行 —— 上面牌名（柔和暗金色），下面剩余数量（可点击减 1）。
数量颜色：4 张柔和灰绿；3/2 张暗金；1 张柔和暗红；0 张灰色。
功能：导入单张/批量/文件夹、显示原图、待确认列表、重置、折叠。
半透明：setWindowOpacity(0.92) + 样式表不用纯黑背景。
"""
from __future__ import annotations

import hashlib
import sys
from pathlib import Path
from uuid import uuid4

from PySide6.QtCore import QBuffer, QIODevice, Qt
from PySide6.QtGui import QKeySequence, QPixmap, QShortcut
from PySide6.QtWidgets import (
    QApplication, QCheckBox, QComboBox, QFileDialog, QGridLayout, QHBoxLayout, QLabel, QListWidget,
    QMainWindow, QMessageBox, QPushButton, QVBoxLayout, QWidget, QInputDialog,
)

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from capture.importer import Importer, ImportRecord
from game_profiles.doudizhu import RANKS, DISPLAY
from state.counter import CardCounter, Detection
from state.game_tracker import GameTracker
from vision.recognizer import TemplateRecognizer
from vision.visualize import visualize
from vision.image_io import decode_image
from vision.known_layout import is_compatible_layout
from display.screenshot_preview import ScreenshotPreviewDialog, read_layout, reading_text

SUPPORTED_IMAGE_SUFFIXES = {".png", ".jpg", ".jpeg", ".bmp", ".webp"}

GOLD = "#c9a86a"
GREEN4 = "#8fa998"
RED1 = "#c07a7a"
GRAY0 = "#888888"
BG = "#2e2e33"       # 石墨灰，非纯黑
PANEL = "#3a3a41"
TEXT = "#e8e6e0"


def count_color(n: int) -> str:
    if n >= 4:
        return GREEN4
    if n in (2, 3):
        return GOLD
    if n == 1:
        return RED1
    return GRAY0


class MainWindow(QMainWindow):
    def __init__(self, output_dir: str | Path = "output"):
        super().__init__()
        self.setWindowTitle("斗地主智能记牌器 V1.0")
        self.setWindowOpacity(0.92)
        self.counter = CardCounter()
        self.recognizer = TemplateRecognizer()
        self.importer = Importer(output_dir)
        self.output_dir = Path(output_dir)
        self._collapsed = False
        self._preview_archive: ImportRecord | None = None
        self._table_replay = None
        self.game_tracker: GameTracker | None = None
        self._table_drafts: dict[str, dict] = {}
        self.count_buttons: dict[str, QPushButton] = {}
        self.setAcceptDrops(True)
        self._build_ui()
        self.paste_shortcut = QShortcut(QKeySequence.StandardKey.Paste, self)
        self.paste_shortcut.activated.connect(self._import_clipboard)
        self.refresh()

    def _build_ui(self):
        root = QWidget()
        self.setCentralWidget(root)
        root.setStyleSheet(f"background:{BG}; color:{TEXT};")
        layout = QVBoxLayout(root)
        layout.setSpacing(6)
        layout.setContentsMargins(8, 8, 8, 8)

        # 15 列 × 2 行
        grid = QGridLayout()
        grid.setSpacing(3)
        for col, rank in enumerate(RANKS):
            name = QLabel(DISPLAY[rank])
            name.setAlignment(Qt.AlignCenter)
            name.setStyleSheet(f"color:{GOLD}; font-size:15px; font-weight:bold; background:{PANEL};")
            grid.addWidget(name, 0, col)
            btn = QPushButton("4")
            btn.setFixedSize(38, 30)
            btn.setToolTip("左键 -1，右键 +1")
            btn.setStyleSheet(f"color:{GREEN4}; font-size:14px; background:{PANEL}; border:1px solid #55555e;")
            btn.clicked.connect(lambda _=False, r=rank: self._on_count_clicked(r))
            btn.setContextMenuPolicy(Qt.ContextMenuPolicy.CustomContextMenu)
            btn.customContextMenuRequested.connect(lambda _pos, r=rank: self._on_count_right_clicked(r))
            self.count_buttons[rank] = btn
            grid.addWidget(btn, 1, col)
        layout.addLayout(grid)

        self.detail_widget = QWidget()
        detail = QVBoxLayout(self.detail_widget)
        detail.setSpacing(6)
        detail.setContentsMargins(0, 0, 0, 0)

        btn_row = QHBoxLayout()
        for text, slot in [
            ("导入单张", self._import_single),
            ("批量导入", self._import_batch),
            ("导入文件夹", self._import_folder),
            ("粘贴截图", self._import_clipboard),
            ("人工修正", self._manual_set),
            ("撤销", self._undo_manual),
            ("重置", self._reset),
        ]:
            b = QPushButton(text)
            if text == "粘贴截图":
                b.setToolTip("手动从剪贴板导入已复制图片（Ctrl+V），不自动截屏")
            elif text == "撤销":
                b.setToolTip("撤销上一步手动计数调整（不影响已确认桌面事件）")
            b.clicked.connect(slot)
            btn_row.addWidget(b)
        detail.addLayout(btn_row)

        self.image_label = QLabel("尚未导入截图（手动导入 / Ctrl+V 粘贴 / 拖入图片，不自动截屏）")
        self.image_label.setAlignment(Qt.AlignCenter)
        self.image_label.setMinimumHeight(90)
        self.image_label.setStyleSheet(f"background:{PANEL}; color:#bbbbbb;")
        detail.addWidget(self.image_label)

        self.recognition_label = QLabel()
        self.recognition_label.setWordWrap(True)
        self.recognition_label.setVisible(False)
        detail.addWidget(self.recognition_label)
        preview_actions = QHBoxLayout()
        self.recognition_button = QPushButton("查看识别")
        self.recognition_button.setEnabled(False)
        self.recognition_button.clicked.connect(self._open_recognition_preview)
        preview_actions.addWidget(self.recognition_button)
        self.hand_preview_toggle = QCheckBox("手牌定位预览")
        self.hand_preview_button = QPushButton("框选手牌区")
        self.hand_preview_toggle.toggled.connect(self._update_preview_controls)
        self.hand_preview_button.clicked.connect(self._open_hand_preview)
        preview_actions.addWidget(self.hand_preview_toggle)
        preview_actions.addWidget(self.hand_preview_button)
        self.table_review_toggle = QCheckBox("桌面出牌复核")
        self.table_review_toggle.toggled.connect(self._update_table_review_controls)
        preview_actions.addWidget(self.table_review_toggle)
        preview_actions.addStretch()
        detail.addLayout(preview_actions)
        table_actions = QHBoxLayout()
        self.table_review_images = QComboBox()
        self.table_review_images.setAccessibleName("选择归档截图")
        self.table_review_button = QPushButton("复核桌面出牌")
        self.table_review_button.clicked.connect(self._open_table_review)
        table_actions.addWidget(self.table_review_images, stretch=1)
        table_actions.addWidget(self.table_review_button)
        self.table_review_save = QPushButton("保存复核")
        self.table_review_open = QPushButton("打开复核")
        self.table_review_save.clicked.connect(self._save_table_review)
        self.table_review_open.clicked.connect(self._load_table_review)
        table_actions.addWidget(self.table_review_save)
        table_actions.addWidget(self.table_review_open)
        self.table_history_button = QPushButton("已确认出牌")
        self.table_history_button.clicked.connect(self._open_table_history)
        table_actions.addWidget(self.table_history_button)
        detail.addLayout(table_actions)
        self._update_preview_controls()

        detail.addWidget(QLabel("待确认（低置信度，未扣牌）：双击一条可确认扣牌"))
        self.pending_list = QListWidget()
        self.pending_list.itemDoubleClicked.connect(self._confirm_pending_item)
        detail.addWidget(self.pending_list)
        layout.addWidget(self.detail_widget)

        bottom = QHBoxLayout()
        self.collapse_btn = QPushButton("折叠")
        self.collapse_btn.clicked.connect(self._toggle_collapse)
        bottom.addWidget(self.collapse_btn)
        self.pin_checkbox = QCheckBox("置顶")
        self.pin_checkbox.setToolTip("切换窗口始终置顶")
        self.pin_checkbox.toggled.connect(self._toggle_stay_on_top)
        bottom.addWidget(self.pin_checkbox)
        self.status_label = QLabel("剩余 54 张")
        bottom.addWidget(self.status_label, stretch=1)
        layout.addLayout(bottom)

    # -- 界面刷新 --
    def refresh(self):
        for rank in RANKS:
            n = self.counter.remaining[rank]
            btn = self.count_buttons[rank]
            btn.setText(str(n))
            btn.setStyleSheet(
                f"color:{count_color(n)}; font-size:14px; background:{PANEL}; border:1px solid #55555e;")
        status = f"剩余 {self.counter.total_remaining()} 张"
        if self.table_review_toggle.isChecked() and self._table_drafts:
            status += f" · 待桌面复核 {len(self._table_drafts)} 张"
        bombs = self.counter.bomb_candidates()
        rocket = self.counter.has_rocket()
        hints = []
        if bombs:
            hints.append(f"潜在炸弹 {len(bombs)} 组")
        if rocket:
            hints.append("双王未出")
        if hints:
            status += " · " + " / ".join(hints)
        self.status_label.setText(status)
        tip_parts = []
        if bombs:
            tip_parts.append("潜在炸弹（仍剩4张）：" + " ".join(DISPLAY[r] for r in bombs))
        if rocket:
            tip_parts.append("双王未出（大王+小王）")
        self.status_label.setToolTip("\n".join(tip_parts))
        self._update_table_review_controls()
        self.pending_list.clear()
        for i, item in enumerate(self.counter.pending):
            self.pending_list.addItem(f"{i}: {DISPLAY[item['rank']]} 置信度 {item['confidence']:.2f} 来源 {item.get('source','')}")

    # -- 交互 --
    def _on_count_clicked(self, rank: str):
        if not self.counter.click_decrement(rank):
            QMessageBox.information(self, "提示", f"{DISPLAY[rank]} 已为 0 张，无法再减。")
        self.refresh()

    def _on_count_right_clicked(self, rank: str):
        if not self.counter.click_increment(rank):
            self.status_label.setText(f"{DISPLAY[rank]} 已达上限，无法再加")
            return
        self.refresh()

    def _undo_manual(self):
        undone = self.counter.undo_last_manual()
        if undone is None:
            self.status_label.setText("没有可撤销的手动计数操作")
            return
        self.refresh()

    def _toggle_stay_on_top(self, checked: bool):
        was_visible = self.isVisible()
        self.setWindowFlag(Qt.WindowType.WindowStaysOnTopHint, checked)
        if was_visible:
            self.show()

    def _manual_set(self):
        rank_display, ok = QInputDialog.getItem(self, "人工修正", "选择点数：", list(DISPLAY.values()), 0, False)
        if not ok:
            return
        rank = [k for k, v in DISPLAY.items() if v == rank_display][0]
        value, ok2 = QInputDialog.getInt(self, "人工修正", f"{rank_display} 剩余改为：", self.counter.remaining[rank], 0, 4)
        if ok2:
            try:
                self.counter.set_remaining(rank, value)
            except ValueError as e:
                QMessageBox.warning(self, "修正失败", str(e))
        self.refresh()

    def _reset(self):
        if QMessageBox.question(self, "重置", "确定重置为新一局（54 张）吗？") == QMessageBox.Yes:
            self.counter.reset()
            self.table_review_images.clear()
            self._table_drafts.clear()
            self._table_replay = None
            self.game_tracker = None
            self._preview_archive = None
            self.recognition_label.clear()
            self.recognition_label.hide()
            self.recognition_button.setEnabled(False)
            self._update_preview_controls()
            self.image_label.setText("已重置，尚未导入截图")
            self.refresh()

    def _toggle_collapse(self):
        self._collapsed = not self._collapsed
        self.detail_widget.setVisible(not self._collapsed)
        self.collapse_btn.setText("展开" if self._collapsed else "折叠")
        self.adjustSize()

    def _confirm_pending_item(self, item):
        idx = int(item.text().split(":")[0])
        if self.counter.confirm_pending(idx):
            self.status_label.setText("已确认一条待确认，扣牌完成")
        self.refresh()

    def _update_preview_controls(self):
        enabled = self.hand_preview_toggle.isChecked()
        self.hand_preview_button.setVisible(enabled)
        self.hand_preview_button.setEnabled(enabled and self._preview_archive is not None)

    def _open_recognition_preview(self):
        if self._preview_archive is None or not self.recognition_button.isEnabled():
            return
        try:
            dialog = ScreenshotPreviewDialog(self._preview_archive, self)
        except (OSError, ValueError) as exc:
            QMessageBox.warning(self, "截图识别预览失败", str(exc))
            return
        dialog.exec()
        dialog.deleteLater()

    def _open_hand_preview(self):
        archive = self._preview_archive
        if not self.hand_preview_toggle.isChecked() or archive is None:
            return
        from display.hand_preview import HandPreviewDialog

        try:
            dialog = HandPreviewDialog(archive, self)
        except (OSError, ValueError) as exc:
            QMessageBox.warning(self, "手牌预览失败", str(exc))
            return
        dialog.exec()
        dialog.deleteLater()

    def _update_table_review_controls(self):
        enabled = self.table_review_toggle.isChecked()
        started = bool(
            self.table_review_images.count() or self.counter.seen_hashes or self.counter.pending
            or any(row.get("manual") != "reset" for row in self.counter.history)
        )
        self.table_review_toggle.setEnabled(not started)
        self.table_review_toggle.setToolTip(
            "重置后可切换模式。" if started else "开启后只归档截图，由人工复核桌面出牌。"
        )
        self.table_review_images.setVisible(enabled)
        self.table_review_button.setVisible(enabled)
        self.table_review_button.setEnabled(enabled and self.table_review_images.count() > 0)
        self.table_review_save.setVisible(enabled)
        self.table_review_save.setEnabled(enabled and self.table_review_images.count() > 0)
        self.table_review_open.setVisible(enabled)
        self.table_review_open.setEnabled(enabled and not started)
        self.table_history_button.setVisible(enabled)
        self.table_history_button.setEnabled(
            enabled and any(row.get("manual") == "table_event" for row in self.counter.history)
        )

    def _review_archives(self):
        return [self.table_review_images.itemData(i) for i in range(self.table_review_images.count())]

    def _open_table_history(self):
        if not self.table_history_button.isEnabled():
            return
        from display.table_history import TableHistoryDialog

        events = [row for row in self.counter.history if row.get("manual") == "table_event"]
        dialog = TableHistoryDialog(events, self._review_archives(), self)
        dialog.exec()
        dialog.deleteLater()

    def _review_replay(self):
        if self._table_replay is None:
            from tracking.play_replay import PlayReplay
            round_id = uuid4().hex
            self._table_replay = PlayReplay(round_id)
            self.game_tracker = GameTracker(round_id, validate_rules=False)
        elif self.game_tracker is None or self.game_tracker.round_id != self._table_replay.round_id:
            self.game_tracker = GameTracker(self._table_replay.round_id, validate_rules=False)
        return self._table_replay

    def _review_tracker(self) -> GameTracker:
        replay = self._review_replay()
        if self.game_tracker is None:
            self.game_tracker = GameTracker(replay.round_id, validate_rules=False)
        return self.game_tracker

    def _save_table_review(self):
        if not self.table_review_save.isEnabled():
            return
        path, _ = QFileDialog.getSaveFileName(self, "保存桌面复核", "", "复核会话 (*.json)")
        if not path:
            return
        from tracking.review_session import ReviewSession

        try:
            ReviewSession(self.counter, self._review_replay(), self._review_archives(), self._table_drafts).save(Path(path))
        except (OSError, ValueError) as exc:
            QMessageBox.warning(self, "保存复核失败", str(exc))
        else:
            self.status_label.setText("复核会话已保存")

    def _load_table_review(self):
        if not self.table_review_open.isEnabled():
            return
        path, _ = QFileDialog.getOpenFileName(self, "打开桌面复核", "", "复核会话 (*.json)")
        if not path:
            return
        from tracking.review_session import ReviewSession

        try:
            session = ReviewSession.load(Path(path), self.importer.imported_dir)
        except (OSError, AttributeError, ValueError, TypeError, KeyError) as exc:
            QMessageBox.warning(self, "打开复核失败", str(exc))
            return
        self.counter, self._table_replay = session.counter, session.replay
        self.game_tracker = GameTracker(session.replay.round_id, validate_rules=False)
        for row in session.counter.history:
            if row.get("manual") == "table_event":
                ev = row["evidence"]
                self.game_tracker.record_play_event(
                    row["event_id"], ev["player"], row["deducted"],
                    confidence=1.0, source=ev.get("filename", ""), frame_id=ev.get("pixel_sha256"),
                )
        self._table_drafts = session.drafts
        self.table_review_images.clear()
        for archive in session.archives:
            self.table_review_images.addItem(archive.src.name, archive)
        if session.archives:
            self.table_review_images.setCurrentIndex(len(session.archives) - 1)
            self._present_import(session.archives[-1])
        else:
            self.refresh()

    def _open_table_review(self):
        archive = self.table_review_images.currentData()
        if not self.table_review_toggle.isChecked() or archive is None:
            return
        from display.table_review import TableReviewDialog
        try:
            index = self.table_review_images.currentIndex()
            previous = self.table_review_images.itemData(index - 1) if index > 0 else None
            dialog = TableReviewDialog(
                archive, self._review_replay(), self.counter, self,
                drafts=self._table_drafts, previous_archive=previous,
                tracker=self._review_tracker(),
            )
        except (OSError, ValueError) as exc:
            QMessageBox.warning(self, "桌面出牌复核失败", str(exc))
            return
        dialog.exec()
        dialog.deleteLater()
        self.refresh()

    # -- 导入 + 识别 + 记牌 --
    def _process_file(self, path: str):
        rec = self.importer.import_single(path)
        self._process_record(rec)

    def _process_record(self, rec: ImportRecord):
        if self.table_review_toggle.isChecked():
            self.table_review_images.addItem(rec.src.name, rec)
            self.table_review_images.setCurrentIndex(self.table_review_images.count() - 1)
            self._present_import(rec)
            return
        try:
            image = decode_image(rec.read_verified_bytes(), source=rec.stored)
        except (OSError, ValueError) as exc:
            QMessageBox.warning(self, "截图识别失败", str(exc))
            return
        if is_compatible_layout(image):
            if self.table_review_toggle.isEnabled():
                self.table_review_toggle.setChecked(True)
                self.table_review_images.addItem(rec.src.name, rec)
                self.table_review_images.setCurrentIndex(self.table_review_images.count() - 1)
            self._present_import(rec)
            return
        if self.counter.has_seen(image_hash=rec.sha256):
            self._present_import(rec, duplicate=True)
            return
        try:
            pixel_hash = rec.decoded_pixel_hash()
            if self.counter.has_seen(pixel_hash=pixel_hash):
                self._present_import(rec, duplicate=True)
                return
            detections = self.recognizer.recognize(str(rec.stored))
        except (OSError, ValueError) as exc:
            QMessageBox.warning(self, "截图识别失败", str(exc))
            return
        result = self.counter.apply(
            [Detection(rank=d.rank, confidence=d.confidence, bbox=d.bbox) for d in detections],
            source=rec.src.name, image_hash=rec.sha256, pixel_hash=pixel_hash,
        )
        if result.duplicate:
            self._present_import(rec, duplicate=True)
            return
        # 可视化与失败图留档
        vis_name = f"vis_{rec.sha256[:12]}.png"
        try:
            visualize(str(rec.stored), detections, self.output_dir / "visualized" / vis_name)
        except Exception:
            pass
        if not detections:
            (self.output_dir / "failed").mkdir(parents=True, exist_ok=True)
            # 失败图已由 importer 留档在 imported/，这里再记一条说明即可
        self._present_import(rec)

    def _present_import(self, rec: ImportRecord, *, duplicate: bool = False):
        self.recognition_button.setEnabled(False)
        self.recognition_label.clear()
        self.recognition_label.hide()
        pix = QPixmap()
        try:
            raw = rec.read_verified_bytes()
            image = decode_image(raw, source=rec.stored)
            pix.loadFromData(raw)
            reading = read_layout(image)
            if reading is not None:
                self.recognition_label.setText(reading_text(reading) + "\n牌面已读取，桌面事件待核实。")
                self.recognition_label.show()
                self.recognition_button.setEnabled(True)
        except (OSError, ValueError) as exc:
            self.recognition_label.setText(f"截图识别预览失败 · {exc}")
            self.recognition_label.show()
        if pix.isNull():
            self.image_label.setText("归档截图无法显示")
        if not pix.isNull():
            self.image_label.setPixmap(pix.scaled(720, 220, Qt.KeepAspectRatio, Qt.SmoothTransformation))
        self._preview_archive = rec
        self._update_preview_controls()
        if duplicate:
            QMessageBox.information(self, "重复截图", "这张图已经导入过，未重复扣牌。")
        self.refresh()

    def _import_single(self):
        path, _ = QFileDialog.getOpenFileName(self, "选择截图", "", "图片 (*.png *.jpg *.jpeg *.bmp *.webp)")
        if path:
            self._process_file(path)

    def _import_batch(self):
        paths, _ = QFileDialog.getOpenFileNames(self, "批量选择截图", "", "图片 (*.png *.jpg *.jpeg *.bmp *.webp)")
        for p in paths:
            self._process_file(p)

    def _import_folder(self):
        folder = QFileDialog.getExistingDirectory(self, "选择图片文件夹")
        if folder:
            for rec in self.importer.import_folder(folder):
                self._process_record(rec)

    def _import_local_paths(self, paths: list[Path]) -> int:
        count = 0
        for path in paths:
            if path.is_dir():
                for rec in self.importer.import_folder(str(path)):
                    self._process_record(rec)
                    count += 1
            elif path.is_file() and path.suffix.lower() in SUPPORTED_IMAGE_SUFFIXES:
                self._process_file(str(path))
                count += 1
        if count == 0:
            self.status_label.setText("未找到支持的本地图片或文件夹（仅支持 PNG/JPG/BMP/WEBP）")
        return count

    def _import_clipboard(self):
        clipboard = QApplication.clipboard()
        clip_img = clipboard.image()
        if not clip_img.isNull():
            buffer = QBuffer()
            if not buffer.open(QIODevice.OpenModeFlag.WriteOnly) or not clip_img.save(buffer, "PNG"):
                self.status_label.setText("剪贴板图片编码失败，未导入")
                return
            raw_bytes = bytes(buffer.data())
            sha12 = hashlib.sha256(raw_bytes).hexdigest()[:12]
            clip_dir = self.output_dir / "clipboard"
            clip_dir.mkdir(parents=True, exist_ok=True)
            target = clip_dir / f"clipboard_{sha12}.png"
            if not target.exists():
                target.write_bytes(raw_bytes)
            self._process_file(str(target))
            return
        mime = clipboard.mimeData()
        if mime is not None and mime.hasUrls():
            local_paths = [Path(url.toLocalFile()) for url in mime.urls() if url.isLocalFile()]
            if local_paths and self._import_local_paths(local_paths) > 0:
                return
        self.status_label.setText("剪贴板中没有可用图片（请先手动截屏或复制图片）")

    def dragEnterEvent(self, event):
        mime = event.mimeData()
        if mime is not None and mime.hasUrls():
            paths = [Path(url.toLocalFile()) for url in mime.urls() if url.isLocalFile()]
            if any(p.is_dir() or (p.is_file() and p.suffix.lower() in SUPPORTED_IMAGE_SUFFIXES) for p in paths):
                event.acceptProposedAction()
                return
        event.ignore()

    def dropEvent(self, event):
        mime = event.mimeData()
        if mime is None or not mime.hasUrls():
            event.ignore()
            return
        paths = [Path(url.toLocalFile()) for url in mime.urls() if url.isLocalFile()]
        if self._import_local_paths(paths) > 0:
            event.acceptProposedAction()
        else:
            event.ignore()


def main() -> int:
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument("--smoke", action="store_true", help="只创建窗口后退出，用于自动化冒烟测试")
    args = parser.parse_args()
    app = QApplication(sys.argv)
    win = MainWindow()
    win.show()
    if args.smoke:
        from PySide6.QtCore import QTimer
        QTimer.singleShot(300, app.quit)
    return app.exec()


if __name__ == "__main__":
    raise SystemExit(main())
