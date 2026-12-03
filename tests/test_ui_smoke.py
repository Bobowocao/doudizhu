import os
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from PySide6.QtWidgets import QApplication
from display.main_window import MainWindow, count_color


def test_ui_15_columns_and_click(tmp_path):
    app = QApplication.instance() or QApplication([])
    win = MainWindow(output_dir=str(tmp_path / "out"))
    assert len(win.count_buttons) == 15
    assert win.counter.total_remaining() == 54
    # 点一下 2 的数量按钮，应从 4 减到 3
    win.count_buttons["2"].click()
    assert win.counter.remaining["2"] == 3
    assert win.count_buttons["2"].text() == "3"
    # 折叠/展开
    win.collapse_btn.click()
    assert win.detail_widget.isHidden()
    win.collapse_btn.click()
    assert not win.detail_widget.isHidden()
    win.close()


def test_count_colors():
    assert count_color(4) != count_color(1) != count_color(0)
    assert count_color(3) == count_color(2)
