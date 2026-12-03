@echo off
REM Windows 11 一键启动（需先装 Python 3.11）
REM 用法：双击 run.bat；首次运行会自动建 venv 并装依赖。
setlocal
cd /d %~dp0
if not exist .venv (
  echo 正在创建虚拟环境 .venv ...
  py -3.11 -m venv .venv
  if errorlevel 1 python -m venv .venv
)
call .venv\Scripts\activate.bat
pip install -q -r requirements.txt
python -m app.main
endlocal
