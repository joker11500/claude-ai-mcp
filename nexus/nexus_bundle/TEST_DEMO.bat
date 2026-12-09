@echo off
chcp 65001 >nul
title NEXUS - MT5 DEMO SELF-TEST
cd /d "%~dp0"

set "PYCMD="
python --version >nul 2>&1 && set "PYCMD=python"
if not defined PYCMD (
    py -3 --version >nul 2>&1 && set "PYCMD=py -3"
)
if not defined PYCMD (
    echo [ERROR] Python is not installed. Get Python 3.11+ 64-bit from https://www.python.org/downloads/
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
