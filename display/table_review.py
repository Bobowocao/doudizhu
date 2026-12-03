"""人工核实桌面区域、座位和回合后，提交一次出牌事件。"""
from __future__ import annotations

import re

from PySide6.QtWidgets import (
    QCheckBox, QComboBox, QDialogButtonBox, QFormLayout, QLabel, QLineEdit, QSpinBox,
)

from display.hand_preview import ArchivedSelectionDialog
from game_profiles.doudizhu import DISPLAY, normalize_rank
from rules.doudizhu_rules import HandType, classify_hand
from tracking.frame_comparison import compare_frames
from vision.image_io import decode_image
from display.screenshot_preview import read_layout, reading_text
from vision.known_layout import VERSION as LAYOUT_VERSION
from tracking.dedup import pixel_sha256
from tracking.event_detector import CONFIRMED, DUPLICATE, INCONSISTENT, EventInference
from tracking.play_replay import FrameObservation, PlayIdentity
from vision.region import REGION_VERSION, region_pixels

_HAND_TYPE_LABELS = {
    HandType.SINGLE: "单张",
    HandType.PAIR: "对子",
    HandType.TRIPLE: "三张",
    HandType.TRIPLE_WITH_SINGLE: "三带一",
    HandType.TRIPLE_WITH_PAIR: "三带二",
    HandType.STRAIGHT: "顺子",
    HandType.DOUBLE_STRAIGHT: "连对",
    HandType.AIRPLANE: "纯飞机",
    HandType.AIRPLANE_WITH_SINGLES: "飞机带单",
    HandType.AIRPLANE_WITH_PAIRS: "飞机带对",
    HandType.FOUR_WITH_TWO_SINGLES: "四带两单",
    HandType.FOUR_WITH_TWO_PAIRS: "四带两对",
    HandType.BOMB: "炸弹",
    HandType.ROCKET: "王炸",
}


class TableReviewDialog(ArchivedSelectionDialog):
    def __init__(self, archive, replay, counter, parent=None, *, drafts=None, previous_archive=None, tracker=None):
        super().__init__(archive, parent, vertical_reserve=460)
        self.setWindowTitle("桌面出牌复核")
        self.archive = archive
        self.replay = replay
        self.counter = counter
        self.tracker = tracker
        self.drafts = drafts
        self.frame_id = pixel_sha256(self._image)
        self.previous_archive = previous_archive
        self.comparison = None
        self.comparison_evidence = None
        height, width = self._image.shape[:2]
        self.region_version = REGION_VERSION
        self.automatic_reading = read_layout(self._image)
        self.canvas.guide = region_pixels("table", width, height)
        if self.automatic_reading is not None:
            self.canvas.guide = tuple(self.automatic_reading.get("table_guide", (560, 195, 1436, 423)))
            self.region_version = LAYOUT_VERSION
            summary = QLabel(reading_text(self.automatic_reading))
            summary.setWordWrap(True)
            self.content.addWidget(summary)
        self.comparison_label = QLabel()
        self.comparison_label.setWordWrap(True)
        self._compare_previous()
        self.content.addWidget(self.comparison_label)
        self.canvas.setAccessibleName("绿色虚线内拖动框选桌面出牌")
        self.canvas.selection_finished.connect(self._select)

        self.player = QComboBox()
        for label, seat in (("待核实", None), ("本方", "self"), ("左侧", "left"), ("右侧", "right")):
            self.player.addItem(label, seat)
        self.turn = QSpinBox()
        self.turn.setRange(0, 999)
        self.turn.setSpecialValueText("待核实")
        self.turn.setToolTip("使用整局统一的动作序号。同一事件的多张截图使用同一个序号。")
        self.cards = QLineEdit()
        self.cards.setMaxLength(100)
        self.cards.setPlaceholderText("用空格分开，如 2 2 Q Q")
        form = QFormLayout()
        form.addRow("出牌座位", self.player)
        form.addRow("局内回合", self.turn)
        form.addRow("点数", self.cards)
        self.hand_type_label = QLabel("待输入点数")
        form.addRow("规则牌型", self.hand_type_label)
        self.content.addLayout(form)
        self.verified = QCheckBox("已核实出牌区、座位、回合和点数")
        self.content.addWidget(self.verified)
        self.status = QLabel()
        self.status.setWordWrap(True)
        self.content.addWidget(self.status)
        buttons = QDialogButtonBox(QDialogButtonBox.StandardButton.Cancel)
        buttons.button(QDialogButtonBox.StandardButton.Cancel).setText("关闭")
        buttons.rejected.connect(self.reject)
        if self.drafts is not None:
            draft_button = buttons.addButton("暂存待复核", QDialogButtonBox.ButtonRole.ActionRole)
            draft_button.setAutoDefault(False)
            draft_button.clicked.connect(self._save_draft)
        if self.previous_archive is not None:
            previous_button = buttons.addButton("查看上一帧", QDialogButtonBox.ButtonRole.ActionRole)
            previous_button.setAutoDefault(False)
            previous_button.clicked.connect(self._view_previous)
        self.confirm_button = buttons.addButton("确认扣牌", QDialogButtonBox.ButtonRole.ActionRole)
        self.confirm_button.setAutoDefault(False)
        self.confirm_button.clicked.connect(self._confirm)
        self.content.addWidget(buttons)
        self.player.currentIndexChanged.connect(self._changed)
        self.turn.valueChanged.connect(self._changed)
        self.cards.textChanged.connect(self._changed)
        self.verified.toggled.connect(self._update_controls)
        if self.drafts is not None and self.frame_id in self.drafts:
            draft = self.drafts[self.frame_id]
            self.player.setCurrentIndex(self.player.findData(draft["player"]))
            self.turn.setValue(draft["turn"])
            self.cards.setText(draft["cards"])
            self._select(tuple(draft["roi"]) if draft["roi"] else None)
        elif self.automatic_reading is not None:
            table = self.automatic_reading["table"]
            if table["status"] == "visible":
                self.cards.setText(" ".join(table["cards"]))
                self._select(tuple(table["box"]))
                if self.comparison and self.comparison["status"] == "self_candidate":
                    self.player.setCurrentIndex(self.player.findData("self"))
                if self.comparison and self.comparison["status"] == "repeated_candidate":
                    self._suggest_existing_event()
        self._update_controls()

    def _compare_previous(self):
        if self.previous_archive is None:
            self.comparison_label.setText("首张导入截图，出牌身份待核实。")
            return
        try:
            previous_image = decode_image(
                self.previous_archive.read_verified_bytes(), source=self.previous_archive.stored,
            )
            previous_reading = read_layout(previous_image)
        except (OSError, ValueError) as exc:
            self.comparison_label.setText(f"上一帧不可核对 · {exc}")
            return
        self.comparison = compare_frames(previous_reading, self.automatic_reading)
        status = self.comparison["status"]
        descriptions = {
            "unavailable": "画面尺寸不适配，出牌身份待核实",
            "unreadable_hand": "手牌含未识别点数，出牌身份待核实",
            "round_boundary": "上一帧为结算，请核对牌局边界",
            "hand_growth": "手牌增加，请核对发牌阶段、牌局边界与导入顺序",
            "empty": "当前为空桌，出牌身份待核实",
            "obscured": "当前桌面遮挡，点数与出牌身份待复核",
            "settlement": "当前为结算，出牌身份待复核",
            "self_candidate": "手牌减少与桌面牌一致，候选为本方出牌，回合待核实",
            "gap": "手牌减少与桌面牌不一致，可能漏拍动作",
            "repeated_candidate": "手牌未变且桌面像素一致，候选为同一出牌",
            "unresolved": "现有变化不足以确定出牌座位和回合",
        }
        removed = " ".join(DISPLAY[rank] for rank in self.comparison["removed"]) or "无"
        added = " ".join(DISPLAY[rank] for rank in self.comparison["added"]) or "无"
        self.comparison_label.setText(
            f"上一帧 {self.previous_archive.src.name} · 手牌减少 {removed} · 增加 {added}\n"
            f"{descriptions[status]}。按导入顺序比较，请核对同局与先后顺序。"
        )
        if status not in ("unavailable", "unreadable_hand"):
            self.comparison_evidence = {
                "previous_filename": self.previous_archive.src.name,
                "previous_sha256": self.previous_archive.sha256,
                "previous_pixel_sha256": pixel_sha256(previous_image),
                "order": "import_order", **self.comparison,
            }

    def _suggest_existing_event(self):
        previous_frame = self.comparison_evidence["previous_pixel_sha256"]
        confirmed = {row.get("event_id") for row in self.counter.history}
        for row in self.replay.identity_state()["turns"]:
            key = PlayIdentity(self.replay.round_id, row["turn"], row["player"])
            if previous_frame in row["frames"] and not row["conflict"] and key.event_id in confirmed:
                self.player.setCurrentIndex(self.player.findData(row["player"]))
                self.turn.setValue(row["turn"])
                self.comparison_label.setText(self.comparison_label.text() + " 已找到上一帧确认事件，请复核关联。")
                break

    def _view_previous(self):
        try:
            dialog = ArchivedSelectionDialog(self.previous_archive, self)
        except (OSError, ValueError) as exc:
            self.status.setText(f"上一帧不可查看 · {exc}")
            return
        dialog.setWindowTitle("上一帧原图")
        buttons = QDialogButtonBox(QDialogButtonBox.StandardButton.Close)
        buttons.button(QDialogButtonBox.StandardButton.Close).setText("关闭")
        buttons.rejected.connect(dialog.reject)
        dialog.content.addWidget(buttons)
        dialog.exec()
        dialog.deleteLater()

    def _save_draft(self):
        self.drafts[self.frame_id] = {
            "sha256": self.archive.sha256, "roi": list(self.canvas.region) if self.canvas.region else None,
            "player": self.player.currentData(), "turn": self.turn.value(), "cards": self.cards.text(),
        }
        self.status.setText("已暂存待复核 · 未扣牌")

    def _select(self, box):
        self.canvas.region = box
        self.canvas.update()
        self._changed()

    def _changed(self):
        self.verified.setChecked(False)
        self._update_controls()

    def _problem(self):
        if self.canvas.region is None:
            return "先在绿色虚线内框选桌面出牌。"
        x, y, w, h = self.canvas.region
        gx, gy, gw, gh = self.canvas.guide
        if w < 8 or h < 8 or x < gx or y < gy or x+w > gx+gw or y+h > gy+gh:
            return "选区须在绿色虚线内，并包含清晰点数。"
        if self.player.currentData() is None or self.turn.value() < 1 or not self.cards.text().strip():
            return "补齐座位、回合和点数。"
        return None

    def _update_hand_type_hint(self):
        raw_text = self.cards.text().strip()
        if not raw_text:
            self.hand_type_label.setText("待输入点数")
            return
        tokens = [token for token in re.split(r"[\s,，、]+", raw_text) if token]
        play = classify_hand(tokens)
        if play is None:
            self.hand_type_label.setText("未匹配经典三人斗地主标准牌型（仅提示）")
        else:
            cn = _HAND_TYPE_LABELS.get(play.hand_type, play.hand_type.value)
            self.hand_type_label.setText(f"{cn} · 主点 {DISPLAY.get(play.main_rank, play.main_rank)}（{play.length} 张）")

    def _update_controls(self):
        self._update_hand_type_hint()
        problem = self._problem()
        self.confirm_button.setEnabled(problem is None and self.verified.isChecked())
        if problem:
            self.status.setText(f"待复核 · {problem}")
        elif not self.verified.isChecked():
            self.status.setText(f"原图选区 {self.canvas.region} · 核对后勾选确认。")
        else:
            self.status.setText(f"原图选区 {self.canvas.region} · 等待确认扣牌。")

    def _confirm(self):
        if self._problem() or not self.verified.isChecked():
            return
        cards = tuple(token for token in re.split(r"[\s,，、]+", self.cards.text().strip()) if token)
        try:
            cards = tuple(normalize_rank(card) for card in cards)
            self.archive.read_verified_bytes()
            if self.comparison_evidence is not None:
                self.previous_archive.read_verified_bytes()
        except (ValueError, OSError) as exc:
            self.status.setText(f"待复核 · {exc}")
            return
        key = PlayIdentity(self.replay.round_id, self.turn.value(), self.player.currentData())
        evidence = {
            "filename": self.archive.src.name,
            "archive": str(self.archive.stored), "sha256": self.archive.sha256,
            "pixel_sha256": self.frame_id, "roi": list(self.canvas.region), "roi_version": self.region_version,
            "round_id": key.round_id, "turn": key.turn, "player": key.player,
        }

        if self.comparison_evidence is not None:
            evidence["comparison"] = self.comparison_evidence

        def submit(event_id, checked_cards):
            result = self.counter.apply_table_event(event_id, checked_cards, evidence)
            if result.duplicate:
                return EventInference(status=DUPLICATE, reason="同一事件已经确认，未重复扣牌")
            if not result.deducted:
                return EventInference(status=INCONSISTENT, reason="剩余牌不足，整次未扣，可更正后重试")
            return EventInference(status=CONFIRMED, event_id=event_id, cards=result.deducted)

        frame = FrameObservation(key.round_id, self.frame_id, "table", "play", cards, key, verified=True)
        result = self.replay.confirm_observation(frame, submit)
        if result.status in (CONFIRMED, DUPLICATE) and self.drafts is not None:
            self.drafts.pop(self.frame_id, None)
        if result.status == CONFIRMED:
            if self.tracker is not None:
                self.tracker.record_play_event(
                    key.event_id, key.player, cards, confidence=1.0,
                    source=self.archive.src.name, frame_id=self.frame_id,
                )
            self.status.setText(f"已确认 · 扣除 {len(cards)} 张 · 第 {key.turn} 回合")
        else:
            self.status.setText(result.reason)
