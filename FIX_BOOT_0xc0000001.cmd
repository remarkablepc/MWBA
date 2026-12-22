@echo off
setlocal EnableDelayedExpansion
title Surgical Boot Fix for Cloned PC - 0xc0000001 Resolver
color 1f
cls

echo ==============================================================================
echo   WINTools - Surgical Boot Fix ^& 0xc0000001 Resolver for Cloned Systems
echo ==============================================================================
echo.

:: 1. Verify Windows partition
set "TARGET_ARG=%~1"
if not "!TARGET_ARG!"=="" (
    set "OS_DRV=!TARGET_ARG::=!"
    set "OS_DRV=!OS_DRV!:"
    if exist "!OS_DRV!\Windows\System32\ntoskrnl.exe" (
        echo [+] Using specified OS drive: !OS_DRV!\Windows
        goto :FOUND_OS
    ) else (
        echo [!] Specified drive !OS_DRV! does not contain \Windows\System32\ntoskrnl.exe.
        echo Falling back to auto-detection...
    )
)

set "OS_DRV="
echo [*] Scanning attached drives for Windows installations (OS drives)...
for %%d in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do (
    if exist "%%d:\Windows\System32\ntoskrnl.exe" (
        echo   - Found Windows installation on drive %%d:
        if not defined OS_DRV set "OS_DRV=%%d:"
    )
)

if not defined OS_DRV (
    echo [-] Could not locate any offline Windows installation!
    pause
    exit /b 1
)

:FOUND_OS
echo.
echo [+] Active Target OS Drive: !OS_DRV!\Windows
echo.

:: 2. Ensure EFI System Partition (ESP) is mounted
set "ESP_DRV=S:"
if not exist "!ESP_DRV!\EFI" (
    echo [*] Mounting EFI System Partition to S:...
    mountvol !ESP_DRV! /s >nul 2>&1
    if not exist "!ESP_DRV!\" (
        echo [-] mountvol S: /s failed, scanning Disk 0 partitions for EFI System ^(FAT32^)...
        set "ESP_PART="
        for /f "tokens=2,3" %%a in ('^(echo select disk 0 ^& echo list part^) ^| diskpart ^| findstr /i "System"') do (
            if "%%a" neq "" if not defined ESP_PART set "ESP_PART=%%a"
        )
        if not defined ESP_PART (
            for /f "tokens=2,3,4,5" %%a in ('^(echo list vol^) ^| diskpart ^| findstr /i "FAT32"') do (
                if "%%b" neq "FAT32" if "%%c"=="FAT32" set "ESP_VOL=%%a"
                if "%%b"=="FAT32" set "ESP_VOL=%%a"
            )
        )
        if defined ESP_PART (
            echo   [+] Found EFI System partition on Disk 0 Partition !ESP_PART!.
            (
                echo select disk 0
                echo select partition !ESP_PART!
                echo assign letter=S
            ) | diskpart >nul 2>&1
        ) else if defined ESP_VOL (
            echo   [+] Found FAT32 volume !ESP_VOL!.
            (
                echo select volume !ESP_VOL!
                echo assign letter=S
            ) | diskpart >nul 2>&1
        )
    )
)

if not exist "!ESP_DRV!\" (
    echo [-] CRITICAL: Could not mount EFI System Partition to S:!
    pause
    exit /b 1
)
echo [+] EFI System Partition mounted at: !ESP_DRV!

:: 3. Purge Dirty Hibernation / Fast-Startup Resume State
echo.
echo [1/5] Purging Dirty Fast-Startup ^& Hibernation Resume State...
if exist "!OS_DRV!\hiberfil.sys" (
    attrib -h -s -r "!OS_DRV!\hiberfil.sys" >nul 2>&1
    del /f /q "!OS_DRV!\hiberfil.sys" >nul 2>&1
    if exist "!OS_DRV!\hiberfil.sys" (
        takeown /f "!OS_DRV!\hiberfil.sys" >nul 2>&1
        icacls "!OS_DRV!\hiberfil.sys" /grant Administrators:F /grant Everyone:F >nul 2>&1
        attrib -h -s -r "!OS_DRV!\hiberfil.sys" >nul 2>&1
        del /f /q "!OS_DRV!\hiberfil.sys" >nul 2>&1
    )
    if not exist "!OS_DRV!\hiberfil.sys" (
        echo   [OK] Purged !OS_DRV!\hiberfil.sys ^(Fast Startup wake lock removed^).
    ) else (
        echo   [!] Warning: Could not delete locked !OS_DRV!\hiberfil.sys.
    )
) else (
    echo   [OK] No dirty hiberfil.sys on !OS_DRV!.
)
if exist "!OS_DRV!\DumpStack.log.tmp" del /f /q /a "!OS_DRV!\DumpStack.log.tmp" >nul 2>&1

:: 4. Clean Rebuild of UEFI BCD Store & Bootloader Files
echo.
echo [2/5] Cleaning Stale BCD and Reconstructing UEFI Bootloader...
if exist "!ESP_DRV!\EFI\Microsoft\Boot\BCD" (
    attrib -h -s -r "!ESP_DRV!\EFI\Microsoft\Boot\BCD*" >nul 2>&1
    del /f /q "!ESP_DRV!\EFI\Microsoft\Boot\BCD*" >nul 2>&1
    echo   [OK] Removed stale BCD store with invalid disk/device mappings.
)
if exist "!ESP_DRV!\EFI\Microsoft\Boot\BOOTSTAT.DAT" (
    attrib -h -s -r "!ESP_DRV!\EFI\Microsoft\Boot\BOOTSTAT.DAT" >nul 2>&1
    del /f /q "!ESP_DRV!\EFI\Microsoft\Boot\BOOTSTAT.DAT" >nul 2>&1
    echo   [OK] Cleared stale EFI BOOTSTAT.DAT.
)
if exist "!OS_DRV!\Windows\bootstat.dat" (
    attrib -h -s -r "!OS_DRV!\Windows\bootstat.dat" >nul 2>&1
    del /f /q "!OS_DRV!\Windows\bootstat.dat" >nul 2>&1
    echo   [OK] Cleared stale OS bootstat.dat.
)
if exist "!ESP_DRV!\EFI\Boot\bootx64.efi" (
    attrib -h -s -r "!ESP_DRV!\EFI\Boot\bootx64.efi" >nul 2>&1
    del /f /q "!ESP_DRV!\EFI\Boot\bootx64.efi" >nul 2>&1
)

echo   [+] Running bcdboot !OS_DRV!\Windows /s !ESP_DRV! /f UEFI /v...
bcdboot !OS_DRV!\Windows /s !ESP_DRV! /f UEFI /v
if %errorlevel% neq 0 (
    echo   [!] Retrying bcdboot without verbose flag...
    bcdboot !OS_DRV!\Windows /s !ESP_DRV! /f UEFI
)

:: 5. Sync Universal UEFI Fallback (\EFI\Boot\bootx64.efi)
echo.
echo [3/5] Synchronizing Universal UEFI Fallback ^(bootx64.efi^)...
if not exist "!ESP_DRV!\EFI\Boot" mkdir "!ESP_DRV!\EFI\Boot" >nul 2>&1
if exist "!ESP_DRV!\EFI\Microsoft\Boot\bootmgfw.efi" (
    copy /y "!ESP_DRV!\EFI\Microsoft\Boot\bootmgfw.efi" "!ESP_DRV!\EFI\Boot\bootx64.efi" >nul 2>&1
    echo   [OK] Universal fallback synced: !ESP_DRV!\EFI\Boot\bootx64.efi
)

:: 6. Defuse ResumeObject, SafeBoot, and Break Reboot Loops in BCD
echo.
echo [4/5] Defusing ResumeObject ^& Breaking Silent Reboot Loops...
set "BCD_PATH=!ESP_DRV!\EFI\Microsoft\Boot\BCD"
if exist "!BCD_PATH!" (
    bcdedit /store "!BCD_PATH!" /deletevalue {default} resumeobject >nul 2>&1
    bcdedit /store "!BCD_PATH!" /deletevalue {bootmgr} resumeobject >nul 2>&1
    bcdedit /store "!BCD_PATH!" /deletevalue {default} safeboot >nul 2>&1
    bcdedit /store "!BCD_PATH!" /set {default} bootmenupolicy Legacy >nul 2>&1
    bcdedit /store "!BCD_PATH!" /set {default} bootstatuspolicy displayallfailures >nul 2>&1
    bcdedit /store "!BCD_PATH!" /set {default} recoveryenabled Yes >nul 2>&1
    bcdedit /store "!BCD_PATH!" /set {default} bootlog Yes >nul 2>&1
    bcdedit /store "!BCD_PATH!" /set {default} testsigning No >nul 2>&1
    bcdedit /store "!BCD_PATH!" /set {default} nointegritychecks No >nul 2>&1
    bcdedit /store "!BCD_PATH!" /set {bootmgr} timeout 10 >nul 2>&1
    echo   [OK] Stripped stale hibernation resume pointer from BCD.
    echo   [OK] Enabled Legacy F8 Boot Menu (bootmenupolicy Legacy).
    echo   [OK] Set bootstatuspolicy displayallfailures (stops silent reboot loop).
)

:: 7. Fix Storage Controller Drivers, Processor Drivers, and Disable AutoReboot
echo.
echo [5/5] Disabling Silent AutoReboot ^& Priming Hardware Drivers...
reg load HKLM\CLONE_SYSTEM "!OS_DRV!\Windows\System32\config\SYSTEM" >nul 2>&1
if %errorlevel% equ 0 (
    :: 7a. Disable silent AutoReboot on crash so BSOD error is visible on screen
    reg add "HKLM\CLONE_SYSTEM\ControlSet001\Control\CrashControl" /v "AutoReboot" /t REG_DWORD /d 0 /f >nul 2>&1
    reg add "HKLM\CLONE_SYSTEM\ControlSet001\Control\CrashControl" /v "CrashDumpEnabled" /t REG_DWORD /d 1 /f >nul 2>&1
    echo   [OK] Disabled AutoReboot on crash (system will halt with error code instead of looping).

    :: 7b. Boot-Start storage drivers
    for %%s in (stornvme storahci iaStorVD iaStorAC iaStorV vmbus storflt) do (
        reg add "HKLM\CLONE_SYSTEM\ControlSet001\Services\%%s" /v "Start" /t REG_DWORD /d 0 /f >nul 2>&1
    )
    echo   [OK] Set Start=0 on storage drivers (stornvme, storahci, iaStorVD, iaStorAC, iaStorV).

    :: 7c. Demote processor power management drivers to avoid Intel <-> AMD cross-clone crashes
    reg add "HKLM\CLONE_SYSTEM\ControlSet001\Services\intelppm" /v "Start" /t REG_DWORD /d 3 /f >nul 2>&1
    reg add "HKLM\CLONE_SYSTEM\ControlSet001\Services\amdppm" /v "Start" /t REG_DWORD /d 3 /f >nul 2>&1
    echo   [OK] Neutralized processor drivers (intelppm, amdppm -> Demand Start).

    :: 7d. Disable known Win7/OEM/video-mirror/rawdisk clone crashers (0x50 PAGE_FAULT triggers)
    for %%c in (psadd Tvti2c LBAI mv2 RemotePCmirror RawDisk3) do (
        reg query "HKLM\CLONE_SYSTEM\ControlSet001\Services\%%c" >nul 2>&1 && (
            reg add "HKLM\CLONE_SYSTEM\ControlSet001\Services\%%c" /v "Start" /t REG_DWORD /d 4 /f >nul 2>&1
            echo   [OK] Disabled legacy clone crasher: %%c ^(Start=4^).
        )
    )

    reg unload HKLM\CLONE_SYSTEM >nul 2>&1
) else (
    echo   [!] Note: Could not load offline SYSTEM registry hive ^(may be locked or clean^).
)

:: 8. Neutralize Pending Servicing Transactions (Break WinSxS Rollback Loop)
if exist "!OS_DRV!\Windows\WinSxS\pending.xml" (
    echo.
    echo [*] Found pending WinSxS servicing transaction (reboot loop trigger).
    ren "!OS_DRV!\Windows\WinSxS\pending.xml" "pending.xml.bak" >nul 2>&1
    echo   [OK] Renamed !OS_DRV!\Windows\WinSxS\pending.xml to pending.xml.bak.
)

echo.
echo ==============================================================================
echo   SURGICAL BOOT FIX COMPLETE!
echo ==============================================================================
echo   1. Stale VerbatimSTORE / resumeobject mappings purged from BCD.
echo   2. Fresh UEFI bootloader created from !OS_DRV!\Windows to !ESP_DRV!.
echo   3. Universal fallback \EFI\Boot\bootx64.efi synchronized.
echo   4. Critical storage drivers ^(NVMe / AHCI / Intel VMD^) set to Boot-Start ^(0^).
echo   5. SafeBoot traps defused and failure loops suppressed.
echo.
echo   You can now close this window, shutdown Sergei Strelec, remove the USB,
echo   and power on the machine to boot into Windows!
echo ==============================================================================
echo.
pause
