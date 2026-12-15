@echo off
setlocal EnableDelayedExpansion
set "SCRIPT_DIR=%~dp0"

where powershell.exe >nul 2>&1
if %ERRORLEVEL%==0 (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%Fix-InaccessibleBootDevice.ps1" %*
    goto :done
)

echo [WARN] powershell.exe not found in WinPE — running pure-CMD VMD fallback...
set "TARGET_DRV="
for %%L in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do (
    if exist "%%L:\Windows\System32\config\SYSTEM" (
        set "TARGET_DRV=%%L:"
        goto :found_drv
    )
)
echo [FAIL] No offline Windows drive found.
goto :done

:found_drv
echo [OK] Offline Windows: !TARGET_DRV!\Windows
set "VMD_DIR="
for /d %%D in ("X:\Windows\System32\DriverStore\FileRepository\iastorvd.inf_*") do set "VMD_DIR=%%~fD"
if "!VMD_DIR!"=="" (
    echo [FAIL] No iastorvd.inf_* found in WinPE DriverStore.
    goto :done
)
echo [INFO] Injecting !VMD_DIR! into !TARGET_DRV!\ ...
dism.exe /Image:!TARGET_DRV!\ /Add-Driver /Driver:"!VMD_DIR!"

:done
set "EC=%ERRORLEVEL%"
if "%~1"=="" pause
exit /b %EC%
