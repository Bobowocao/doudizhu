"""程序入口：python -m app.main 或 python app/main.py"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from display.main_window import main

if __name__ == "__main__":
    raise SystemExit(main())
