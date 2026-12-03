"""Read-only rank preview of a verified, calibrated screenshot."""
from PySide6.QtCore import Qt
from PySide6.QtWidgets import QDialogButtonBox, QLabel

from display.hand_preview import ArchivedSelectionDialog
from game_profiles.doudizhu import DISPLAY
from vision.known_layout import KnownLayoutRecognizer, is_compatible_layout


def read_layout(image):
    if not is_compatible_layout(image):
        return None
    return KnownLayoutRecognizer().recognize_compatible(image)


def reading_text(reading):
    hand = " ".join(DISPLAY.get(item["rank"], "待复核") for item in reading["hand"]) or "空手"
    table = reading["table"]
    states = {"empty": "空桌", "obscured": "特效遮挡，点数待复核", "settlement": "结算画面"}
    cards = " ".join(DISPLAY[rank] for rank in table["cards"])
    return f"手牌 {hand}\n桌面 {cards or states[table['status']]}"


class ScreenshotPreviewDialog(ArchivedSelectionDialog):
    def __init__(self, archive, parent=None):
        super().__init__(archive, parent, vertical_reserve=240)
        self.setWindowTitle("截图识别预览")
        self.reading = read_layout(self._image)
        if self.reading is None:
            raise ValueError("当前自动识别适配 2556×1179 及同比例截图")
        height, width = self._image.shape[:2]
        self.canvas.region = (0, 0, width, height)
        self.canvas.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents)
        self.canvas.unsetCursor()
        glyphs = self.reading["hand"] + self.reading["table"].get("glyphs", [])
        self.canvas.boxes = [item["box"] for item in glyphs]
        self.canvas.labels = [DISPLAY.get(item["rank"], "?") for item in glyphs]
        summary_text = reading_text(self.reading)
        if self.reading.get("normalized"):
            summary_text += f"\n（已按 {width}×{height} 同比例适配校准布局，坐标已回映至原图）"
        self.summary = QLabel(summary_text)
        self.summary.setWordWrap(True)
        self.content.addWidget(self.summary)
        self.content.addWidget(QLabel("已读取牌面。桌面出牌需核实座位和局内回合后确认扣牌。"))
        buttons = QDialogButtonBox(QDialogButtonBox.StandardButton.Close)
        buttons.button(QDialogButtonBox.StandardButton.Close).setText("关闭")
        buttons.rejected.connect(self.reject)
        self.content.addWidget(buttons)
