@echo off
chcp 65001 >nul
title NEXUS - MT5 DEMO SELF-TEST
cd /d "%~dp0"

set "PYCMD="
rem MetaTrader5 only has builds for Python 3.10-3.14, so prefer a supported version
for %%V in (3.13 3.12 3.11 3.14 3.10) do (
    if not defined PYCMD (
        py -%%V --version >nul 2>&1 && set "PYCMD=py -%%V"
    )
)
if not defined PYCMD (
    python -c "import sys; sys.exit(0 if (3,10) <= sys.version_info[:2] <= (3,14) else 1)" >nul 2>&1 && set "PYCMD=python"
)
if not defined PYCMD (
    echo [ERROR] No Python 3.10-3.14 found. Get Python 3.12 64-bit from https://www.python.org/downloads/
    echo Tick "Add Python to PATH" during installation.
    pause
    exit /b 1
)

%PYCMD% -c "import websockets, MetaTrader5" >nul 2>&1
if errorlevel 1 (
    echo Installing MetaTrader5 and websockets...
    %PYCMD% -m pip install MetaTrader5 websockets
)

%PYCMD% "%~dp0test_demo_connection.py"
echo.
echo Done. Send test_report.txt to Claude if anything FAILED.
pause
