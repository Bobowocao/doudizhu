"""项目根入口（说明书 §3 的 CardCounter/main.py 位置）。

先加载并校验规则配置（牌数和必须为 54，否则报错、不继续），
再交给已有的 PySide6 界面入口。旧的 app/main.py 保留不动，
本文件只是按规格位置补一个根入口，不产生第二套界面。
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from app.application import Application  # noqa: E402
from display.main_window import main  # noqa: E402


if __name__ == "__main__":
    Application.create()  # 校验失败会在这里抛错，程序不启动
    raise SystemExit(main())
