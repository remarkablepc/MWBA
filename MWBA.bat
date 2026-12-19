@echo off
setlocal enabledelayedexpansion
title MWBA - Make Windows Boot Again (Technician Edition)
color 0A

:: ============================================================
:: 1. AUTO-ELEVATE TO ADMINISTRATOR (Skip if already WinPE/SYSTEM)
:: ============================================================
if /i "%SystemDrive%"=="X:" goto :SKIP_ELEVATION
if /i "%USERNAME%"=="SYSTEM" goto :SKIP_ELEVATION

net session >nul 2>&1
if %ERRORLEVEL% NEQ 0 (
    echo.
    echo ============================================================
    echo  [!] Administrator privileges required. Elevating...
    echo ============================================================
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process cmd -ArgumentList '/k \"\"%~f0\"\" %*' -Verb RunAs" 2>nul
    if %ERRORLEVEL% EQU 0 exit /b
)

:SKIP_ELEVATION
cd /d "%~dp0"

:: Prevent .NET Core / pwsh ICU globalization crashes in WinPE
set "DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1"
set "DOTNET_SYSTEM_GLOBALIZATION_PREDEFINED_CULTURES_ONLY=false"

:: ============================================================
:: 2. BULLETPROOF ARCHITECTURE-VALIDATED POWERSHELL LOCATOR
:: Validates every candidate with "exit 0" to prevent x64 WinPE /
:: x86 Client OS architecture mismatch crashes.
:: ============================================================
set "TARGET_PWSH="

:: 2a. Check Portable PowerShell Core (pwsh.exe) on USB drive
for %%p in (
    "%~dp0..\..\bin\pwsh\pwsh.exe"
    "%~dp0..\bin\pwsh\pwsh.exe"
    "%~dp0bin\pwsh\pwsh.exe"
    "%~dp0PowerShell\pwsh.exe"
    "%~dp0pwsh.exe"
    "%~d0\WINTools\bin\pwsh\pwsh.exe"
    "%~d0\bin\pwsh\pwsh.exe"
) do (
    if not defined TARGET_PWSH if exist "%%~fp" (
        "%%~fp" -NoLogo -NoProfile -Command "exit 0" >nul 2>&1
        if !ERRORLEVEL! EQU 0 (
            set "TARGET_PWSH=%%~fp"
            echo [OK] Verified Usable Portable PowerShell: %%~fp
        )
    )
)

:: 2b. Check Sergei Strelec Tools Drives (Y:, B:, S:)
if not defined TARGET_PWSH (
    for %%d in (Y B S) do (
        if not defined TARGET_PWSH if exist "%%d:\Programs\PowerShell\pwsh.exe" (
            "%%d:\Programs\PowerShell\pwsh.exe" -NoLogo -NoProfile -Command "exit 0" >nul 2>&1
            if !ERRORLEVEL! EQU 0 (
                set "TARGET_PWSH=%%d:\Programs\PowerShell\pwsh.exe"
                echo [OK] Verified Strelec PowerShell: %%d:\Programs\PowerShell\pwsh.exe
            )
        )
        if not defined TARGET_PWSH if exist "%%d:\Programs\PowerShell\powershell.exe" (
            "%%d:\Programs\PowerShell\powershell.exe" -NoLogo -NoProfile -Command "exit 0" >nul 2>&1
            if !ERRORLEVEL! EQU 0 (
                set "TARGET_PWSH=%%d:\Programs\PowerShell\powershell.exe"
                echo [OK] Verified Strelec PowerShell: %%d:\Programs\PowerShell\powershell.exe
            )
        )
    )
)

:: 2c. Check Active PATH and Standard System32 / Sysnative
if not defined TARGET_PWSH (
    if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" (
        "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -Command "exit 0" >nul 2>&1
        if !ERRORLEVEL! EQU 0 set "TARGET_PWSH=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
    )
)
if not defined TARGET_PWSH (
    if exist "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" (
        "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -Command "exit 0" >nul 2>&1
        if !ERRORLEVEL! EQU 0 set "TARGET_PWSH=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
    )
)
if not defined TARGET_PWSH (
    if exist "X:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" (
        "X:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -Command "exit 0" >nul 2>&1
        if !ERRORLEVEL! EQU 0 set "TARGET_PWSH=X:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"
    )
)

:: 2d. Scavenge Client Windows Installations across all mounted drives (WinRE Mode)
:: CRITICAL: Must test execution to avoid x64 PE running x86 client powershell!
if not defined TARGET_PWSH (
    for %%d in (C D E F G H I K L M N O P Q R S T U V W Y Z) do (
        if not defined TARGET_PWSH (
            if exist "%%d:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" (
                "%%d:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -Command "exit 0" >nul 2>&1
                if !ERRORLEVEL! EQU 0 (
                    set "TARGET_PWSH=%%d:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"
                    echo [OK] Verified Scavenged Client OS PowerShell: %%d:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe
                )
            )
            if not defined TARGET_PWSH if exist "%%d:\Windows\SysWOW64\WindowsPowerShell\v1.0\powershell.exe" (
                "%%d:\Windows\SysWOW64\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -Command "exit 0" >nul 2>&1
                if !ERRORLEVEL! EQU 0 (
                    set "TARGET_PWSH=%%d:\Windows\SysWOW64\WindowsPowerShell\v1.0\powershell.exe"
                    echo [OK] Verified Scavenged Client OS SysWOW64 PowerShell: %%d:\Windows\SysWOW64\WindowsPowerShell\v1.0\powershell.exe
                )
            )
        )
    )
)

:: 2e. Check PATH fallback
if not defined TARGET_PWSH (
    where pwsh.exe >nul 2>&1 && (
        pwsh.exe -NoLogo -NoProfile -Command "exit 0" >nul 2>&1
        if !ERRORLEVEL! EQU 0 set "TARGET_PWSH=pwsh.exe"
    )
)
if not defined TARGET_PWSH (
    where powershell.exe >nul 2>&1 && (
        powershell.exe -NoLogo -NoProfile -Command "exit 0" >nul 2>&1
        if !ERRORLEVEL! EQU 0 set "TARGET_PWSH=powershell.exe"
    )
)

:: ============================================================
:: 3. EXECUTE MWBA OR LAUNCH NATIVE CMD EMERGENCY MENU
:: ============================================================
set "MWBA_PS1="
for %%s in (
    "%~dp0MWBA.ps1"
    "%~dp0WINTools\tools\MWBA\MWBA.ps1"
    "%~dp0tools\MWBA\MWBA.ps1"
    "%~dp0MWBA\MWBA.ps1"
    "%~dp0..\MWBA.ps1"
    "%~dp0..\tools\MWBA\MWBA.ps1"
    "%~d0\WINTools\tools\MWBA\MWBA.ps1"
    "%~d0\MWBA\MWBA.ps1"
    "%~d0\tools\MWBA\MWBA.ps1"
) do (
    if not defined MWBA_PS1 if exist "%%~fs" set "MWBA_PS1=%%~fs"
)

:: Disable Console QuickEdit mode when PowerShell is available to prevent click-freeze
set "QE_PWSH=%TARGET_PWSH%"
if not defined QE_PWSH (
    where powershell.exe >nul 2>&1 && set "QE_PWSH=powershell.exe"
)
if defined QE_PWSH (
    "!QE_PWSH!" -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "try { Add-Type -MemberDefinition '[DllImport(\"kernel32.dll\")]public static extern IntPtr GetStdHandle(int n);[DllImport(\"kernel32.dll\")]public static extern bool GetConsoleMode(IntPtr h,out int m);[DllImport(\"kernel32.dll\")]public static extern bool SetConsoleMode(IntPtr h,int m);' -Name C -Namespace W -ErrorAction SilentlyContinue; $h=[W.C]::GetStdHandle(-10); $m=0; if([W.C]::GetConsoleMode($h,[ref]$m)){ [W.C]::SetConsoleMode($h, ($m -band (-bnot 0x40)) -bor 0x80) | Out-Null } } catch {}" >nul 2>&1
)

if defined TARGET_PWSH if defined MWBA_PS1 (
    echo [i] Launching MWBA via: !TARGET_PWSH!
    echo [i] Script: !MWBA_PS1!
    echo.
    "%TARGET_PWSH%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "!MWBA_PS1!" %*
    goto :FINISHED
)

:: ============================================================
:: 4. NATIVE CMD EMERGENCY BOOT RECOVERY CONSOLE
:: Used when WinPE lacks PowerShell or client architecture differs
:: ============================================================
:CMD_EMERGENCY_MENU
color 0C
cls
echo ===============================================================================
echo            MWBA EMERGENCY NATIVE CMD BOOT RECOVERY CONSOLE
echo ===============================================================================
echo  [!] Notice: PowerShell runtime not available in this environment.
echo      Executing emergency boot trauma repairs using native Windows utilities.
echo.

call :DETECT_WINDRV
if not defined WINDRV if not defined IRST_PROMPTED (
    set "IRST_PROMPTED=1"
    echo  [!] NO OFFLINE WINDOWS DRIVE DETECTED!
    echo      Your NVMe/SATA drive may be hidden behind Intel VMD/IRST or offline.
    echo.
    where choice.exe >nul 2>&1
    if not errorlevel 1 (
        choice /c YN /n /m "  Load Intel VMD/IRST storage driver & rescan disks now? [Y/N]: "
        if errorlevel 2 (
            rem User declined
        ) else if errorlevel 1 (
            goto :CMD_LOAD_IRST
        )
    ) else (
        set "IRST_NOW="
        set /p "IRST_NOW=  Load Intel VMD/IRST storage driver & rescan disks now? [Y/N]: "
        if /i "!IRST_NOW!"=="Y" goto :CMD_LOAD_IRST
    )
    cls
    echo ===============================================================================
    echo            MWBA EMERGENCY NATIVE CMD BOOT RECOVERY CONSOLE
    echo ===============================================================================
    echo  [!] Notice: PowerShell runtime not available in this environment.
    echo      Executing emergency boot trauma repairs using native Windows utilities.
    echo.
)

if defined WINDRV (
    echo  Target Windows Installation: !WINDRV!\Windows
) else (
    echo  [!] Target Windows Installation: NOT DETECTED ^(NVMe hidden or disk offline^)
    echo      Press [I] to load Intel VMD/IRST storage drivers and rescan/mount disks.
)
echo ===============================================================================
echo.
echo  Emergency Actions:
echo    [1] Arm Safe Mode Minimal ^& Legacy F8 Menu ^(Bypasses crashing filter drivers^)
echo    [2] Disarm Failed System Restore Queues ^(DelayedOperations, RCS, AppX^)
echo    [3] Defuse Pending Servicing Transactions ^(WinSxS pending.xml ^& cleanup.xml^)
echo    [4] Purge Fast Startup Memory ^(hiberfil.sys cold kernel reboot^)
echo    [5] Disable Crashing Security Filter Drivers ^(McAfee, Kaspersky Start=4^)
echo    [6] Surgical Boot Fix ^& 0xc0000001 Cloned System Resolver ^(UEFI BCD, bootx64, Storage Drivers^)
echo    [7] Run Complete Emergency Triage ^(Options 1, 2, 3, 4, 5, 6 Combined^)
echo    [8] Open Interactive Command Shell
echo    [9] Reboot Machine ^(wpeutil reboot^)
echo    [I] Load Intel IRST/VMD Storage Driver ^& Rescan/Mount Disks
echo    [0] Exit
echo.

where choice.exe >nul 2>&1
if not errorlevel 1 (
    choice /c 0123456789I /n /m "Select emergency option [0-9, I]: "
    if errorlevel 11 goto :CMD_LOAD_IRST
    if errorlevel 10 goto :CMD_REBOOT
    if errorlevel 9 ( cmd.exe & goto :CMD_EMERGENCY_MENU )
    if errorlevel 8 goto :CMD_RUN_ALL
    if errorlevel 7 goto :CMD_BOOT_01
    if errorlevel 6 goto :CMD_DISABLE_FILTERS
    if errorlevel 5 goto :CMD_PURGE_HIBER
    if errorlevel 4 goto :CMD_DEFUSE_SERVICING
    if errorlevel 3 goto :CMD_DISARM_RESTORE
    if errorlevel 2 goto :CMD_ARM_SAFEMODE
    if errorlevel 1 goto :FINISHED
    goto :CMD_EMERGENCY_MENU
)

set "EMERG_ACT="
set /p "EMERG_ACT=Select emergency option [0-9, I] (type and press ENTER): "
set "EMERG_ACT=!EMERG_ACT: =!"

if /i "!EMERG_ACT!"=="I" goto :CMD_LOAD_IRST
if "!EMERG_ACT!"=="0" goto :FINISHED
if "!EMERG_ACT!"=="1" goto :CMD_ARM_SAFEMODE
if "!EMERG_ACT!"=="2" goto :CMD_DISARM_RESTORE
if "!EMERG_ACT!"=="3" goto :CMD_DEFUSE_SERVICING
if "!EMERG_ACT!"=="4" goto :CMD_PURGE_HIBER
if "!EMERG_ACT!"=="5" goto :CMD_DISABLE_FILTERS
if "!EMERG_ACT!"=="6" goto :CMD_BOOT_01
if "!EMERG_ACT!"=="7" goto :CMD_RUN_ALL
if "!EMERG_ACT!"=="8" ( cmd.exe & goto :CMD_EMERGENCY_MENU )
if "!EMERG_ACT!"=="9" goto :CMD_REBOOT
goto :CMD_EMERGENCY_MENU

:DETECT_WINDRV
set "WINDRV="
for %%d in (C D E F G H I K L M N O P Q R S T U V W Y Z) do (
    if not defined WINDRV (
        if exist "%%d:\Windows\System32\ntoskrnl.exe" (
            if /i not "%%d:"=="X:" set "WINDRV=%%d:"
        ) else if exist "%%d:\Windows\System32\config\SYSTEM" (
            if /i not "%%d:"=="X:" set "WINDRV=%%d:"
        )
    )
)
exit /b 0

:CMD_LOAD_IRST
echo.
echo ===============================================================================
echo  INTEL VMD / IRST ON-DEMAND DRIVER LOADER ^& DISK RESCAN
echo ===============================================================================
echo.
set "IRST_LOADED=0"

echo [1/4] Scanning local USB and bench paths for Intel IRST/VMD INFs...
for %%b in ("%~dp0." "%~dp0.." "%~dp0..\WINTools" "%~d0\WINTools" "%~d0\.") do (
    for %%r in ("drivers\irst" "Drivers\Intel_IRST" "drivers\VMD" "IRST") do (
        if exist "%%~fb\%%~r" (
            for /r "%%~fb\%%~r" %%f in (iaStorVD.inf iaStorAC.inf) do (
                echo   [*] drvload "%%~ff"
                drvload "%%~ff"
                if not errorlevel 1 set "IRST_LOADED=1"
            )
        )
    )
)
for %%d in (C D E F G H I K L M N O P Q R S T U V W Y Z) do (
    for %%r in ("drivers\irst" "Drivers\Intel_IRST" "drivers\VMD" "IRST") do (
        if exist "%%d:\%%~r" (
            for /r "%%d:\%%~r" %%f in (iaStorVD.inf iaStorAC.inf) do (
                echo   [*] drvload "%%~ff"
                drvload "%%~ff"
                if not errorlevel 1 set "IRST_LOADED=1"
            )
        )
    )
)

call :RESCAN_AND_DETECT_WINDRV
if defined WINDRV goto :IRST_DONE

echo.
echo [2/4] Manual IRST/VMD Driver Folder ^(Optional^):
set "IRST_CUSTOM_DIR="
set /p "IRST_CUSTOM_DIR=  Enter folder path with extracted IRST .inf files (or press ENTER to skip): "
if defined IRST_CUSTOM_DIR (
    set "IRST_CUSTOM_DIR=!IRST_CUSTOM_DIR:"=!"
    if exist "!IRST_CUSTOM_DIR!" (
        for /r "!IRST_CUSTOM_DIR!" %%f in (*.inf) do (
            echo   [*] drvload "%%~ff"
            drvload "%%~ff"
            if not errorlevel 1 set "IRST_LOADED=1"
        )
        call :RESCAN_AND_DETECT_WINDRV
        if defined WINDRV goto :IRST_DONE
    ) else (
        echo   [-] Folder not found: !IRST_CUSTOM_DIR!
    )
)

echo.
echo [3/4] Online On-Demand IRST Fallback...
where curl.exe >nul 2>&1
if not errorlevel 1 (
    where tar.exe >nul 2>&1
    if not errorlevel 1 (
        set "DL_IRST=N"
        where choice.exe >nul 2>&1
        if not errorlevel 1 (
            choice /c YN /n /m "  Download Intel IRST pack from WINTools GitHub now? [Y/N]: "
            if not errorlevel 2 set "DL_IRST=Y"
        ) else (
            set /p "DL_IRST=  Download Intel IRST pack from WINTools GitHub now? [Y/N]: "
        )
        if /i "!DL_IRST!"=="Y" (
            set "IRST_DL_DIR=%TEMP%\mwba_irst"
            if not exist "!IRST_DL_DIR!" mkdir "!IRST_DL_DIR!" >nul 2>&1
            echo   [*] Downloading WINTools archive...
            curl.exe -L -s -o "!IRST_DL_DIR!\wintools.zip" "https://github.com/remarkablepc/WINTools/archive/refs/heads/main.zip"
            if exist "!IRST_DL_DIR!\wintools.zip" (
                echo   [*] Extracting drivers\irst...
                tar.exe -xf "!IRST_DL_DIR!\wintools.zip" -C "!IRST_DL_DIR!" "WINTools-main/drivers/irst" >nul 2>&1
                if exist "!IRST_DL_DIR!\WINTools-main\drivers\irst" (
                    for /r "!IRST_DL_DIR!\WINTools-main\drivers\irst" %%f in (iaStorVD.inf iaStorAC.inf) do (
                        echo   [*] drvload "%%~ff"
                        drvload "%%~ff"
                        if not errorlevel 1 set "IRST_LOADED=1"
                    )
                ) else (
                    echo   [-] No drivers\irst folder found inside downloaded archive.
                )
            ) else (
                echo   [-] Download failed ^(network/NIC may be unavailable in WinPE^).
            )
            call :RESCAN_AND_DETECT_WINDRV
        )
    ) else (
        echo   [i] tar.exe not available; skipping online archive extraction.
    )
) else (
    echo   [i] curl.exe not available; skipping online download.
)

:IRST_DONE
echo.
echo [4/4] Finalizing Disk Detection...
if defined WINDRV (
    echo   [+] SUCCESS: Mounted Windows drive detected at !WINDRV!\Windows
    if defined MWBA_PS1 if exist "!WINDRV!\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" (
        "!WINDRV!\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -Command "exit 0" >nul 2>&1
        if !ERRORLEVEL! EQU 0 (
            echo   [+] Compatible PowerShell detected on !WINDRV!.
            set "LAUNCH_PS=N"
            where choice.exe >nul 2>&1
            if not errorlevel 1 (
                choice /c YN /n /m "  Launch full MWBA.ps1 now? [Y/N]: "
                if not errorlevel 2 set "LAUNCH_PS=Y"
            ) else (
                set /p "LAUNCH_PS=  Launch full MWBA.ps1 now? [Y/N]: "
            )
            if /i "!LAUNCH_PS!"=="Y" (
                "!WINDRV!\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "!MWBA_PS1!"
                goto :FINISHED
            )
        )
    )
) else (
    echo   [-] Offline Windows drive still not detected after IRST/rescan.
    echo       Verify BIOS storage mode, BitLocker lock, or disk health via [8] Shell.
)
pause
goto :CMD_EMERGENCY_MENU

:RESCAN_AND_DETECT_WINDRV
(
    echo automount enable
    echo rescan
) | diskpart >nul 2>&1
call :DETECT_WINDRV
if defined WINDRV exit /b 0
for /l %%i in (0,1,3) do (
    (
        echo select disk %%i
        echo online disk noerr
        echo attributes disk clear readonly noerr
    ) | diskpart >nul 2>&1
)
(
    echo rescan
) | diskpart >nul 2>&1
call :DETECT_WINDRV
exit /b 0

:CMD_ARM_SAFEMODE
if not defined WINDRV (
    echo.
    echo [-] No offline Windows drive detected. Press [I] to load Intel VMD/IRST and rescan disks first.
    pause
    goto :CMD_EMERGENCY_MENU
)
echo.
echo [*] Arming Safe Mode Minimal and Legacy F8 menu in BCD...
bcdedit /set {default} safeboot minimal >nul 2>&1
bcdedit /set {current} safeboot minimal >nul 2>&1
bcdedit /set {default} safebootalternateshell No >nul 2>&1
bcdedit /set {default} bootmenupolicy legacy >nul 2>&1
echo [+] Safe Mode Minimal and Legacy F8 policy armed.
pause
goto :CMD_EMERGENCY_MENU

:CMD_DISARM_RESTORE
if not defined WINDRV (
    echo.
    echo [-] No offline Windows drive detected. Press [I] to load Intel VMD/IRST and rescan disks first.
    pause
    goto :CMD_EMERGENCY_MENU
)
echo.
echo [*] Disarming pending System Restore queues in %WINDRV%\System Volume Information...
set "SRDIR=%WINDRV%\System Volume Information\SystemRestore"
if exist "%SRDIR%\DelayedOperations" (
    takeown /f "%SRDIR%\DelayedOperations" /a >nul 2>&1
    icacls "%SRDIR%\DelayedOperations" /grant Administrators:F /q >nul 2>&1
    ren "%SRDIR%\DelayedOperations" "DelayedOperations.mwba.bak" >nul 2>&1
    echo [+] DelayedOperations renamed to DelayedOperations.mwba.bak
)
if exist "%SRDIR%\RestoreContinuationState" (
    takeown /f "%SRDIR%\RestoreContinuationState" /a >nul 2>&1
    icacls "%SRDIR%\RestoreContinuationState" /grant Administrators:F /q >nul 2>&1
    ren "%SRDIR%\RestoreContinuationState" "RestoreContinuationState.mwba.bak" >nul 2>&1
    echo [+] RestoreContinuationState renamed to RestoreContinuationState.mwba.bak
)
for %%s in (FRStaging AppxStaging AppxProgramDataStaging ComPlusStaging WmiStaging) do (
    if exist "%SRDIR%\%%s" (
        takeown /f "%SRDIR%\%%s" /a /r /d y >nul 2>&1
        icacls "%SRDIR%\%%s" /grant Administrators:F /t /q >nul 2>&1
        ren "%SRDIR%\%%s" "%%s.mwba.bak" >nul 2>&1
        echo [+] %%s renamed to %%s.mwba.bak
    )
)
echo [*] Sanitizing SOFTWARE hive SystemRestore status...
reg load HKLM\MWBA_SW "%WINDRV%\Windows\System32\config\SOFTWARE" >nul 2>&1
if not errorlevel 1 (
    reg add "HKLM\MWBA_SW\Microsoft\Windows NT\CurrentVersion\SystemRestore" /v "SrDelayedError" /t REG_DWORD /d 0 /f >nul 2>&1
    reg add "HKLM\MWBA_SW\Microsoft\Windows NT\CurrentVersion\SystemRestore" /v "RestoreStatusResult" /t REG_DWORD /d 0 /f >nul 2>&1
    reg delete "HKLM\MWBA_SW\Microsoft\Windows NT\CurrentVersion\SystemRestore" /v "RestoreStatusDetails" /f >nul 2>&1
    reg delete "HKLM\MWBA_SW\Microsoft\Windows NT\CurrentVersion\SystemRestore" /v "SrDelayedOperation" /f >nul 2>&1
    reg unload HKLM\MWBA_SW >nul 2>&1
    echo [+] SystemRestore registry state sanitized.
)
pause
goto :CMD_EMERGENCY_MENU

:CMD_DEFUSE_SERVICING
if not defined WINDRV (
    echo.
    echo [-] No offline Windows drive detected. Press [I] to load Intel VMD/IRST and rescan disks first.
    pause
    goto :CMD_EMERGENCY_MENU
)
echo.
echo [*] Defusing servicing transactions in %WINDRV%\Windows\WinSxS...
if exist "%WINDRV%\Windows\WinSxS\pending.xml" (
    takeown /f "%WINDRV%\Windows\WinSxS\pending.xml" /a >nul 2>&1
    icacls "%WINDRV%\Windows\WinSxS\pending.xml" /grant Administrators:F /q >nul 2>&1
    ren "%WINDRV%\Windows\WinSxS\pending.xml" "pending.xml.mwba.bak" >nul 2>&1
    echo [+] pending.xml defused.
) else (
    echo [i] pending.xml not found.
)
if exist "%WINDRV%\Windows\WinSxS\cleanup.xml" (
    takeown /f "%WINDRV%\Windows\WinSxS\cleanup.xml" /a >nul 2>&1
    icacls "%WINDRV%\Windows\WinSxS\cleanup.xml" /grant Administrators:F /q >nul 2>&1
    ren "%WINDRV%\Windows\WinSxS\cleanup.xml" "cleanup.xml.mwba.bak" >nul 2>&1
    echo [+] cleanup.xml defused.
)
pause
goto :CMD_EMERGENCY_MENU

:CMD_PURGE_HIBER
if not defined WINDRV (
    echo.
    echo [-] No offline Windows drive detected. Press [I] to load Intel VMD/IRST and rescan disks first.
    pause
    goto :CMD_EMERGENCY_MENU
)
echo.
echo [*] Purging Fast Startup hibernation memory (%WINDRV%\hiberfil.sys)...
if exist "%WINDRV%\hiberfil.sys" (
    takeown /f "%WINDRV%\hiberfil.sys" /a >nul 2>&1
    icacls "%WINDRV%\hiberfil.sys" /grant Administrators:F /q >nul 2>&1
    attrib -h -s -r "%WINDRV%\hiberfil.sys" >nul 2>&1
    del /f /q /a:h /a:s "%WINDRV%\hiberfil.sys" >nul 2>&1
    if not exist "%WINDRV%\hiberfil.sys" (
        echo [+] hiberfil.sys purged successfully. Cold kernel boot enforced.
    ) else (
        echo [-] Warning: Failed to delete hiberfil.sys.
    )
) else (
    echo [i] No hiberfil.sys present on %WINDRV%.
)
pause
goto :CMD_EMERGENCY_MENU

:CMD_DISABLE_FILTERS
if not defined WINDRV (
    echo.
    echo [-] No offline Windows drive detected. Press [I] to load Intel VMD/IRST and rescan disks first.
    pause
    goto :CMD_EMERGENCY_MENU
)
echo.
echo [*] Loading offline SYSTEM hive from %WINDRV%\Windows\System32\config\SYSTEM...
reg load HKLM\MWBA_SYS "%WINDRV%\Windows\System32\config\SYSTEM" >nul 2>&1
if not errorlevel 1 (
    for %%c in (ControlSet001 ControlSet002) do (
        for %%s in (
            mfehidk mfeelamk mfewfpk mfeavfk mfefirek mfencrk mfencbdc mfeaack mfeclnrk mfeplk HipShieldK mfetdi2k
            klim6 klif klflt klwfp kneps klbackupdisk
            srtsp srtsp64 ironx64 eeCtrl erasme sepdrv symevnt
            trufos bdfndisf gzflt bdsvm avckf
            pneteth
        ) do (
            reg query "HKLM\MWBA_SYS\%%c\Services\%%s" >nul 2>&1
            if not errorlevel 1 (
                reg add "HKLM\MWBA_SYS\%%c\Services\%%s" /v "Start" /t REG_DWORD /d 4 /f >nul 2>&1
                echo [+] Disabled service %%s in %%c (Start=4)
            )
        )
    )
    reg unload HKLM\MWBA_SYS >nul 2>&1
    echo [+] Offline SYSTEM hive updated and unloaded cleanly.
) else (
    echo [-] Failed to load SYSTEM hive from %WINDRV%.
)
echo [*] Quarantining filter driver binaries in %WINDRV%\Windows\System32\drivers...
for %%d in (
    mfehidk.sys mfeelamk.sys mfewfpk.sys mfeavfk.sys mfefirek.sys mfencrk.sys mfencbdc.sys mfeaack.sys mfeclnrk.sys mfeplk.sys HipShieldK.sys
    klim6.sys klif.sys klflt.sys klwfp.sys
    pneteth.sys
) do (
    if exist "%WINDRV%\Windows\System32\drivers\%%d" (
        takeown /f "%WINDRV%\Windows\System32\drivers\%%d" /a >nul 2>&1
        icacls "%WINDRV%\Windows\System32\drivers\%%d" /grant Administrators:F /q >nul 2>&1
        ren "%WINDRV%\Windows\System32\drivers\%%d" "%%d.quarantine" >nul 2>&1
        echo [+] Quarantined %%d -^> %%d.quarantine
    )
)
pause
goto :CMD_EMERGENCY_MENU

:CMD_RUN_ALL
if not defined WINDRV (
    echo.
    echo [-] No offline Windows drive detected. Press [I] to load Intel VMD/IRST and rescan disks first.
    pause
    goto :CMD_EMERGENCY_MENU
)
echo.
echo ===============================================================================
echo  RUNNING COMPLETE MWBA EMERGENCY TRIAGE ON %WINDRV%
echo ===============================================================================
echo.
:: 1. Safe Mode
bcdedit /set {default} safeboot minimal >nul 2>&1
bcdedit /set {current} safeboot minimal >nul 2>&1
bcdedit /set {default} bootmenupolicy legacy >nul 2>&1
echo [1/5] Safe Mode Minimal and Legacy F8 armed.

:: 2. Disarm Restore
set "SRDIR=%WINDRV%\System Volume Information\SystemRestore"
if exist "%SRDIR%\DelayedOperations" ren "%SRDIR%\DelayedOperations" "DelayedOperations.mwba.bak" >nul 2>&1
if exist "%SRDIR%\RestoreContinuationState" ren "%SRDIR%\RestoreContinuationState" "RestoreContinuationState.mwba.bak" >nul 2>&1
for %%s in (FRStaging AppxStaging AppxProgramDataStaging ComPlusStaging WmiStaging) do (
    if exist "%SRDIR%\%%s" (
        takeown /f "%SRDIR%\%%s" /a /r /d y >nul 2>&1
        icacls "%SRDIR%\%%s" /grant Administrators:F /t /q >nul 2>&1
        ren "%SRDIR%\%%s" "%%s.mwba.bak" >nul 2>&1
    )
)
reg load HKLM\MWBA_SW "%WINDRV%\Windows\System32\config\SOFTWARE" >nul 2>&1
if not errorlevel 1 (
    reg add "HKLM\MWBA_SW\Microsoft\Windows NT\CurrentVersion\SystemRestore" /v "SrDelayedError" /t REG_DWORD /d 0 /f >nul 2>&1
    reg add "HKLM\MWBA_SW\Microsoft\Windows NT\CurrentVersion\SystemRestore" /v "RestoreStatusResult" /t REG_DWORD /d 0 /f >nul 2>&1
    reg delete "HKLM\MWBA_SW\Microsoft\Windows NT\CurrentVersion\SystemRestore" /v "RestoreStatusDetails" /f >nul 2>&1
    reg delete "HKLM\MWBA_SW\Microsoft\Windows NT\CurrentVersion\SystemRestore" /v "SrDelayedOperation" /f >nul 2>&1
    reg unload HKLM\MWBA_SW >nul 2>&1
)
echo [2/5] Failed System Restore queues disarmed.

:: 3. Defuse Servicing
if exist "%WINDRV%\Windows\WinSxS\pending.xml" (
    takeown /f "%WINDRV%\Windows\WinSxS\pending.xml" /a >nul 2>&1
    icacls "%WINDRV%\Windows\WinSxS\pending.xml" /grant Administrators:F /q >nul 2>&1
    ren "%WINDRV%\Windows\WinSxS\pending.xml" "pending.xml.mwba.bak" >nul 2>&1
)
if exist "%WINDRV%\Windows\WinSxS\cleanup.xml" (
    takeown /f "%WINDRV%\Windows\WinSxS\cleanup.xml" /a >nul 2>&1
    icacls "%WINDRV%\Windows\WinSxS\cleanup.xml" /grant Administrators:F /q >nul 2>&1
    ren "%WINDRV%\Windows\WinSxS\cleanup.xml" "cleanup.xml.mwba.bak" >nul 2>&1
)
echo [3/5] Stuck servicing transactions defused.

:: 4. Purge Hibernation
if exist "%WINDRV%\hiberfil.sys" (
    takeown /f "%WINDRV%\hiberfil.sys" /a >nul 2>&1
    icacls "%WINDRV%\hiberfil.sys" /grant Administrators:F /q >nul 2>&1
    attrib -h -s -r "%WINDRV%\hiberfil.sys" >nul 2>&1
    del /f /q /a:h /a:s "%WINDRV%\hiberfil.sys" >nul 2>&1
)
echo [4/5] Fast Startup memory purged (cold boot enforced).

:: 5. Disable Filter Drivers
reg load HKLM\MWBA_SYS "%WINDRV%\Windows\System32\config\SYSTEM" >nul 2>&1
if not errorlevel 1 (
    for %%c in (ControlSet001 ControlSet002) do (
        for %%s in (
            mfehidk mfeelamk mfewfpk mfeavfk mfefirek mfencrk mfencbdc mfeaack mfeclnrk mfeplk HipShieldK mfetdi2k
            klim6 klif klflt klwfp kneps klbackupdisk
            pneteth
        ) do (
            reg query "HKLM\MWBA_SYS\%%c\Services\%%s" >nul 2>&1
            if not errorlevel 1 (
                reg add "HKLM\MWBA_SYS\%%c\Services\%%s" /v "Start" /t REG_DWORD /d 4 /f >nul 2>&1
            )
        )
    )
    reg unload HKLM\MWBA_SYS >nul 2>&1
)
for %%d in (
    mfehidk.sys mfeelamk.sys mfewfpk.sys mfeavfk.sys mfefirek.sys mfencrk.sys mfencbdc.sys mfeaack.sys mfeclnrk.sys mfeplk.sys HipShieldK.sys
    klim6.sys klif.sys klflt.sys klwfp.sys
    pneteth.sys
) do (
    if exist "%WINDRV%\Windows\System32\drivers\%%d" (
        takeown /f "%WINDRV%\Windows\System32\drivers\%%d" /a >nul 2>&1
        icacls "%WINDRV%\Windows\System32\drivers\%%d" /grant Administrators:F /q >nul 2>&1
        ren "%WINDRV%\Windows\System32\drivers\%%d" "%%d.quarantine" >nul 2>&1
    )
)
echo [5/5] Conflicting security filter drivers disabled and quarantined.

echo.
echo ===============================================================================
echo  [SUCCESS] COMPLETE EMERGENCY TRIAGE FINISHED!
echo  Reboot machine to enter Safe Mode Minimal cleanly.
echo ===============================================================================
pause
goto :CMD_EMERGENCY_MENU

:CMD_BOOT_01
if not defined WINDRV (
    echo.
    echo [-] No offline Windows drive detected. Press [I] to load Intel VMD/IRST and rescan disks first.
    pause
    goto :CMD_EMERGENCY_MENU
)
echo.
echo ===============================================================================
echo  SURGICAL BOOT FIX ^& 0xc0000001 CLONED SYSTEM RESOLVER
echo ===============================================================================
echo.

set "CMD_01_SCRIPT="
for %%s in (
    "%~dp0FIX_BOOT_0xc0000001.cmd"
    "%~dp0WINTools\FIX_BOOT_0xc0000001.cmd"
    "%~dp0tools\MWBA\FIX_BOOT_0xc0000001.cmd"
    "%~dp0..\FIX_BOOT_0xc0000001.cmd"
    "%~d0\WINTools\FIX_BOOT_0xc0000001.cmd"
    "%~d0\WINTools\tools\MWBA\FIX_BOOT_0xc0000001.cmd"
    "%~d0\FIX_BOOT_0xc0000001.cmd"
) do (
    if not defined CMD_01_SCRIPT if exist "%%~fs" set "CMD_01_SCRIPT=%%~fs"
)

if defined CMD_01_SCRIPT (
    echo [*] Launching bundled 0xc0000001 surgical fix: !CMD_01_SCRIPT!
    call "!CMD_01_SCRIPT!" %WINDRV%
    pause
    goto :CMD_EMERGENCY_MENU
)

set "ESP_DRV=S:"
if not exist "!ESP_DRV!\EFI" (
    echo [*] Mounting EFI System Partition to S:...
    mountvol !ESP_DRV! /s >nul 2>&1
    if not exist "!ESP_DRV!\" (
        (
            echo select disk 0
            echo select partition 1
            echo assign letter=S
        ) | diskpart >nul 2>&1
    )
)

if not exist "!ESP_DRV!\" (
    echo [-] Could not automatically mount EFI System Partition to S:.
    echo     Please verify disk partitioning.
    pause
    goto :CMD_EMERGENCY_MENU
)

echo [1/5] Purging Fast Startup dirty wake locks...
if exist "%WINDRV%\hiberfil.sys" (
    attrib -h -s -r "%WINDRV%\hiberfil.sys" >nul 2>&1
    del /f /q "%WINDRV%\hiberfil.sys" >nul 2>&1
    echo   [OK] Purged %WINDRV%\hiberfil.sys
)
if exist "%WINDRV%\DumpStack.log.tmp" del /f /q /a "%WINDRV%\DumpStack.log.tmp" >nul 2>&1

echo [2/5] Cleaning Stale BCD and Reconstructing UEFI Bootloader...
if exist "!ESP_DRV!\EFI\Microsoft\Boot\BCD" (
    attrib -h -s -r "!ESP_DRV!\EFI\Microsoft\Boot\BCD*" >nul 2>&1
    del /f /q "!ESP_DRV!\EFI\Microsoft\Boot\BCD*" >nul 2>&1
)
if exist "!ESP_DRV!\EFI\Boot\bootx64.efi" (
    attrib -h -s -r "!ESP_DRV!\EFI\Boot\bootx64.efi" >nul 2>&1
    del /f /q "!ESP_DRV!\EFI\Boot\bootx64.efi" >nul 2>&1
)
bcdboot "%WINDRV%\Windows" /s !ESP_DRV! /f UEFI /v >nul 2>&1
if !errorlevel! neq 0 (
    bcdboot "%WINDRV%\Windows" /s !ESP_DRV! /f UEFI >nul 2>&1
)
echo   [OK] Fresh UEFI BCD created on !ESP_DRV!.

echo [3/5] Synchronizing Universal UEFI Fallback (bootx64.efi)...
if not exist "!ESP_DRV!\EFI\Boot" mkdir "!ESP_DRV!\EFI\Boot" >nul 2>&1
if exist "!ESP_DRV!\EFI\Microsoft\Boot\bootmgfw.efi" (
    copy /y "!ESP_DRV!\EFI\Microsoft\Boot\bootmgfw.efi" "!ESP_DRV!\EFI\Boot\bootx64.efi" >nul 2>&1
    echo   [OK] Synced: !ESP_DRV!\EFI\Boot\bootx64.efi
)

echo [4/5] Defusing ResumeObject ^& Breaking Silent Reboot Loops...
set "BCD_PATH=!ESP_DRV!\EFI\Microsoft\Boot\BCD"
if exist "!BCD_PATH!" (
    bcdedit /store "!BCD_PATH!" /deletevalue {default} resumeobject >nul 2>&1
    bcdedit /store "!BCD_PATH!" /deletevalue {default} safeboot >nul 2>&1
    bcdedit /store "!BCD_PATH!" /set {default} bootmenupolicy Legacy >nul 2>&1
    bcdedit /store "!BCD_PATH!" /set {default} bootstatuspolicy displayallfailures >nul 2>&1
    bcdedit /store "!BCD_PATH!" /set {default} recoveryenabled Yes >nul 2>&1
    bcdedit /store "!BCD_PATH!" /set {bootmgr} timeout 10 >nul 2>&1
    echo   [OK] BCD resilience flags applied.
)

echo [5/5] Disabling Silent AutoReboot ^& Priming Hardware Drivers...
reg load HKLM\MWBA_SYS "%WINDRV%\Windows\System32\config\SYSTEM" >nul 2>&1
if not errorlevel 1 (
    for %%s in (stornvme storahci iaStorVD iaStorAC iaStorV vmbus storflt) do (
        reg add "HKLM\MWBA_SYS\ControlSet001\Services\%%s" /v "Start" /t REG_DWORD /d 0 /f >nul 2>&1
    )
    reg add "HKLM\MWBA_SYS\ControlSet001\Control\CrashControl" /v "AutoReboot" /t REG_DWORD /d 0 /f >nul 2>&1
    reg add "HKLM\MWBA_SYS\ControlSet001\Services\intelppm" /v "Start" /t REG_DWORD /d 3 /f >nul 2>&1
    reg add "HKLM\MWBA_SYS\ControlSet001\Services\amdppm" /v "Start" /t REG_DWORD /d 3 /f >nul 2>&1
    reg unload HKLM\MWBA_SYS >nul 2>&1
    echo   [OK] Storage drivers primed and AutoReboot disabled.
)

echo.
echo [SUCCESS] Surgical boot fix for 0xc0000001 completed!
pause
goto :CMD_EMERGENCY_MENU

:CMD_REBOOT
echo.
echo Rebooting machine...
wpeutil reboot >nul 2>&1
shutdown /r /t 0 >nul 2>&1
exit /b

:FINISHED
echo.
echo ============================================================
echo  MWBA execution finished.
echo ============================================================
