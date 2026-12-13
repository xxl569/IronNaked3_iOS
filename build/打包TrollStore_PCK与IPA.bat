@echo off
chcp 65001 >nul
setlocal
set ROOT=U:\anti\yz\projects\iron_naked3
set GODOT=U:\anti\yz\tools\godot\Godot_v4.3-stable_win64_console.exe
set SHELL_ZIP=%ROOT%\build\ios\IronNaked3_Shell.zip
set OUT_PCK=%ROOT%\build\ios\IronNaked3_iOS.pck
set OUT_IPA=%ROOT%\build\ios\IronNaked3_TrollStore.ipa
set REPORT=%ROOT%\reports\ipa_report.json

if not exist "%SHELL_ZIP%" (
    echo [ERROR] 缺少 iOS 母包壳模板: %SHELL_ZIP%
    echo 请先完成一次云端 CI 编译并将 IronNaked3_Shell.zip 放至 build\ios\ 目录。
    pause
    exit /b 1
)

python "%ROOT%\tools\package_trollstore_ipa.py" export-pck --godot "%GODOT%" --project "%ROOT%\project" --output "%OUT_PCK%"
if errorlevel 1 exit /b 1

python "%ROOT%\tools\package_trollstore_ipa.py" package --app-shell "%SHELL_ZIP%" --pck "%OUT_PCK%" --entitlements "%ROOT%\build\Entitlements_TrollStore.plist" --ldid "U:\anti\yz\tools\ldid.exe" --output "%OUT_IPA%" --report "%REPORT%"
if errorlevel 1 exit /b 1

echo.
echo [OK] TrollStore IPA 已生成: %OUT_IPA%
pause
