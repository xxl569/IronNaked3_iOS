@echo off
chcp 65001 >nul
setlocal

set "GODOT_EXE=U:\anti\yz\tools\godot\Godot_v4.3-stable_win64.exe"
set "PROJ_DIR=U:\anti\yz\projects\iron_naked3\project"
set "ASSETS_DIR=U:\anti\yz\raw_games\1"
set "DLL_PATH=%PROJ_DIR%\bin\windows\iron_bridge.dll"
set "LOG_DIR=U:\anti\yz\scratchpad\261213"

if not exist "%LOG_DIR%" mkdir "%LOG_DIR%"

if not exist "%DLL_PATH%" (
    echo [ERROR] Missing GDExtension DLL: %DLL_PATH%
    echo Please build iron_bridge first: cargo build -p iron_bridge --release
    pause
    exit /b 1
)

if not exist "%ASSETS_DIR%\manifest.json" (
    echo [ERROR] Missing BYOA assets manifest: %ASSETS_DIR%\manifest.json
    pause
    exit /b 1
)

echo Launching Iron Naked III PC 1:1 Preview...
echo Project : %PROJ_DIR%
echo Assets  : %ASSETS_DIR%
echo LogFile : %LOG_DIR%\godot_preview.log

"%GODOT_EXE%" --path "%PROJ_DIR%" --log-file "%LOG_DIR%\godot_preview.log" -- --assets "%ASSETS_DIR%" %*
endlocal
