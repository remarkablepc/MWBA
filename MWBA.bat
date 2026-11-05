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
if defined TARGET_PWSH (
    echo [i] Launching MWBA via: !TARGET_PWSH!
    echo.
    "%TARGET_PWSH%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0MWBA.ps1" %*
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

:: Detect Offline Windows Drive
set "WINDRV="
for %%d in (C D E F G H I K L M N O P Q R S T U V W Y Z) do (
    if not defined WINDRV (
        if exist "%%d:\Windows\System32\ntoskrnl.exe" (
            if not "%%d:"=="X:" set "WINDRV=%%d:"
        )
    )
)
if not defined WINDRV set "WINDRV=C:"
echo  Target Windows Installation: %WINDRV%\Windows
echo ===============================================================================
echo.
echo  Emergency Actions:
echo    [1] Arm Safe Mode Minimal ^& Legacy F8 Menu (Bypasses crashing filter drivers)
echo    [2] Disarm Failed System Restore Queues (DelayedOperations, RCS, AppX)
echo    [3] Defuse Pending Servicing Transactions (WinSxS pending.xml ^& cleanup.xml)
echo    [4] Purge Fast Startup Memory (hiberfil.sys cold kernel reboot)
echo    [5] Disable Crashing Security Filter Drivers (McAfee, Kaspersky Start=4)
echo    [6] Run Complete Emergency Triage (Options 1, 2, 3, 4, 5 Combined)
echo    [7] Open Interactive Command Shell
echo    [8] Reboot Machine (wpeutil reboot)
echo    [0] Exit
echo.

set /p "EMERG_ACT=Select emergency option [0-8, default: 6]: "
if "!EMERG_ACT!"=="" set "EMERG_ACT=6"

if "!EMERG_ACT!"=="1" goto :CMD_ARM_SAFEMODE
if "!EMERG_ACT!"=="2" goto :CMD_DISARM_RESTORE
if "!EMERG_ACT!"=="3" goto :CMD_DEFUSE_SERVICING
if "!EMERG_ACT!"=="4" goto :CMD_PURGE_HIBER
if "!EMERG_ACT!"=="5" goto :CMD_DISABLE_FILTERS
if "!EMERG_ACT!"=="6" goto :CMD_RUN_ALL
if "!EMERG_ACT!"=="7" ( cmd.exe & goto :CMD_EMERGENCY_MENU )
if "!EMERG_ACT!"=="8" goto :CMD_REBOOT
if "!EMERG_ACT!"=="0" goto :FINISHED
goto :CMD_EMERGENCY_MENU

:CMD_ARM_SAFEMODE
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
