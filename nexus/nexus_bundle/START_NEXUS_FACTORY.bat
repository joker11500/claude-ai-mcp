@echo off
chcp 65001 >nul
title NEXUS SMART FACTORY - MT5 LAUNCHER
cd /d "%~dp0"

echo ==============================================================
echo   NEXUS SMART FACTORY // ONE-CLICK MT5 LAUNCHER
echo ==============================================================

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
    echo [ERROR] No Python 3.10-3.14 found - MetaTrader5 does not support newer versions yet
    echo Please install Python 3.12 64-bit from https://www.python.org/downloads/
    echo IMPORTANT: Tick "Add Python to PATH" during installation.
    echo.
    echo Opening standalone dashboard in browser instead...
    start "" "%~dp0nexus_smart_factory.html"
    pause
    exit /b 1
)

echo [1/3] Checking required Python packages (MetaTrader5, websockets)...
%PYCMD% -c "import websockets, MetaTrader5" >nul 2>&1
if errorlevel 1 (
    echo Installing MetaTrader5 and websockets...
    %PYCMD% -m pip install --upgrade pip >nul 2>&1
    %PYCMD% -m pip install MetaTrader5 websockets
)

echo [2/3] Opening dashboard in browser in 3 seconds...
start "" /min cmd /c "timeout /t 3 /nobreak >nul & start "" http://localhost:8080"

echo [3/3] Starting MT5 Real-Time Bridge Server...
echo.
%PYCMD% "%~dp0mt5_factory_bridge.py"
pause
