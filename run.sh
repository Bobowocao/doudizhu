#!/bin/bash
# Linux/mac 开发机冒烟启动（Windows 请用 run.bat）
cd "$(dirname "$0")"
if [ ! -d .venv ]; then python3 -m venv .venv; fi
# shellcheck disable=SC1091
. .venv/bin/activate
pip install -q -r requirements.txt
python -m app.main "$@"
