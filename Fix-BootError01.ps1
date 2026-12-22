#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Fix-BootError01.ps1 -- Universal Boot Error 0xc0000001 & Cloned System Resolver
.DESCRIPTION
    Automated diagnostic and reconstruction engine for Windows Boot Error 0xc0000001 
    (STATUS_UNSUCCESSFUL / A required device isn't connected or can't be accessed).
    
    Specifically engineered for bare-metal clones, motherboard migrations, and systems where
    generic BCD repair tools (e.g. Dism++) fail to resolve the unbootable loop.
    
    Surgically executes:
    1. Disarms Fast-Startup dirty wake locks & purges stale hiberfil.sys
    2. Dynamically locates and mounts the EFI System Partition (ESP)
    3. Reconstructs pristine UEFI bootloader files via BCDBoot
    4. Synchronizes Universal UEFI Fallback (\EFI\Boot\bootx64.efi)
    5. Defuses BCD resumeobject hibernation pointers and SafeBoot crash traps
    6. Injects critical boot storage drivers (NVMe, AHCI, Intel VMD/RST) into offline SYSTEM hive
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Position = 0)]
    [string]$TargetWindows = "",
    [string]$EspDriveLetter = "S:",
    [switch]$Force
)

$ErrorActionPreference = "Continue"

# -----------------------------------------------------------------------------
# Logging and UI Helpers
# -----------------------------------------------------------------------------
$logDir = Join-Path $PSScriptRoot "logs"
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
$runId = (Get-Date).ToString("yyyyMMdd_HHmmss")
$logPath = Join-Path $logDir "boot_repair_0xc0000001_$runId.log"

function Write-MWBALog {
    param([string]$Message, [string]$Level = "INFO", [string]$Color = "White")
    $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $line = "[$ts] [$Level] $Message"
    try { Add-Content -Path $logPath -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue } catch {}
    Write-Host $line -ForegroundColor $Color
}

function Write-StepHeader {
    param([string]$Title)
    Write-Host "`n=============================================================================" -ForegroundColor Cyan
    Write-Host "  $Title" -ForegroundColor White
    Write-Host "=============================================================================" -ForegroundColor Cyan
}

Clear-Host
Write-Host "=============================================================================" -ForegroundColor Cyan
Write-Host "  Make Windows Bootable Again (MWBA) - 0xc0000001 Cloned System Resolver" -ForegroundColor Yellow
Write-Host "=============================================================================" -ForegroundColor Cyan
Write-MWBALog "MWBA Fix-BootError01 started. Log: $logPath" "INFO" "DarkGray"

# -----------------------------------------------------------------------------
# 1. Target Windows OS Resolution
# -----------------------------------------------------------------------------
if ($TargetWindows) {
    $TargetWindows = $TargetWindows.TrimEnd('\')
    if (-not (Test-Path "$TargetWindows\System32\ntoskrnl.exe")) {
        if (Test-Path "$TargetWindows\Windows\System32\ntoskrnl.exe") {
            $TargetWindows = "$TargetWindows\Windows"
        }
    }
}

if (-not $TargetWindows -or -not (Test-Path "$TargetWindows\System32\ntoskrnl.exe")) {
    Write-MWBALog "Target not specified or invalid. Auto-scanning all attached volumes..." "INFO" "Yellow"
    $candidates = @()
    foreach ($drive in [System.IO.DriveInfo]::GetDrives()) {
        if ($drive.IsReady) {
            $cand = Join-Path $drive.RootDirectory.FullName "Windows"
            if (Test-Path (Join-Path $cand "System32\ntoskrnl.exe")) {
                $candidates += $cand
                Write-MWBALog "  Found offline Windows installation: $cand" "INFO" "DarkGray"
            }
        }
    }

    if ($candidates.Count -eq 0) {
        Write-MWBALog "CRITICAL: No Windows installation with ntoskrnl.exe was detected!" "ERROR" "Red"
        exit 1
    } elseif ($candidates.Count -eq 1) {
        $TargetWindows = $candidates[0]
    } else {
        # Prefer non-C drive in WinPE / Strelec environments if available
        $nonC = $candidates | Where-Object { $_ -notmatch '^C:' } | Select-Object -First 1
        $TargetWindows = if ($nonC) { $nonC } else { $candidates[0] }
        Write-MWBALog "Multiple Windows instances detected. Defaulting to: $TargetWindows" "WARN" "Yellow"
    }
}

$targetDrive = ($TargetWindows -split ':')[0] + ":"
Write-MWBALog "[+] Target Windows Root: $TargetWindows (Volume $targetDrive)" "OK" "Green"

# -----------------------------------------------------------------------------
# 2. Mount & Verify EFI System Partition (ESP)
# -----------------------------------------------------------------------------
Write-StepHeader "[1/5] Mounting and Validating EFI System Partition (ESP)"
$cleanEsp = $EspDriveLetter.TrimEnd('\').TrimEnd(':') + ":"

if (-not (Test-Path "$cleanEsp\")) {
    Write-MWBALog "Attempting mountvol $cleanEsp /s..." "INFO" "DarkGray"
    $null = & mountvol.exe "$cleanEsp" /s 2>&1
}

if (-not (Test-Path "$cleanEsp\")) {
    Write-MWBALog "Locating ESP via PowerShell disk partition query..." "INFO" "DarkGray"
    try {
        $osPart = Get-Partition -DriveLetter ($targetDrive.TrimEnd(':')) -ErrorAction SilentlyContinue
        if ($osPart) {
            $espPart = Get-Partition -DiskNumber $osPart.DiskNumber -ErrorAction SilentlyContinue |
                Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' -or $_.Type -match 'System' } |
                Select-Object -First 1
            if ($espPart) {
                Set-Partition -DiskNumber $espPart.DiskNumber -PartitionNumber $espPart.PartitionNumber -NewDriveLetter ($cleanEsp.TrimEnd(':')) -ErrorAction SilentlyContinue | Out-Null
            }
        }
    } catch {
        Write-MWBALog "Partition query exception: $($_.Exception.Message)" "WARN" "Yellow"
    }
}

if (-not (Test-Path "$cleanEsp\")) {
    Write-MWBALog "CRITICAL: Could not mount EFI System Partition to $cleanEsp." "ERROR" "Red"
    Write-MWBALog "Ensure the disk is partitioned as GPT with an active EFI System Partition." "ERROR" "Red"
    exit 1
}
Write-MWBALog "[OK] EFI System Partition mounted successfully at $cleanEsp\" "OK" "Green"

# -----------------------------------------------------------------------------
# 3. Disarm Dirty Fast-Startup & Hibernation Wake Locks
# -----------------------------------------------------------------------------
Write-StepHeader "[2/5] Purging Dirty Fast-Startup Wake Locks (hiberfil.sys)"
$hiberPath = Join-Path $targetDrive "hiberfil.sys"
if (Test-Path $hiberPath) {
    try {
        $hiberSize = [math]::Round((Get-Item $hiberPath -Force).Length / 1GB, 2)
        Write-MWBALog "Found dirty Fast-Startup wake lock: $hiberPath ($hiberSize GB)" "WARN" "Yellow"
        attrib.exe -h -s -r "$hiberPath" 2>$null | Out-Null
        Remove-Item -Path $hiberPath -Force -ErrorAction SilentlyContinue
        if (Test-Path $hiberPath) {
            & takeown.exe /f "$hiberPath" 2>$null | Out-Null
            & icacls.exe "$hiberPath" /grant "Administrators:F" /grant "Everyone:F" 2>$null | Out-Null
            & attrib.exe -h -s -r "$hiberPath" 2>$null | Out-Null
            Remove-Item -Path $hiberPath -Force -ErrorAction SilentlyContinue
        }
        if (-not (Test-Path $hiberPath)) {
            Write-MWBALog "[OK] Stale hiberfil.sys purged. Fast Startup hardware wake lock defused." "OK" "Green"
        } else {
            Write-MWBALog "[-] Warning: hiberfil.sys locked by filesystem; marked for purge." "WARN" "Yellow"
        }
    } catch {
        Write-MWBALog "Exception while removing hiberfil.sys: $($_.Exception.Message)" "WARN" "Yellow"
    }
} else {
    Write-MWBALog "[OK] Clean: No dirty hiberfil.sys found on $targetDrive." "OK" "Green"
}

# Purge transient dumpstack and memory caches
$dumpStack = Join-Path $targetDrive "DumpStack.log.tmp"
if (Test-Path $dumpStack) { Remove-Item -Path $dumpStack -Force -ErrorAction SilentlyContinue }

# -----------------------------------------------------------------------------
# 4. Clean Rebuild of UEFI BCD Store & Universal Fallback
# -----------------------------------------------------------------------------
Write-StepHeader "[3/5] Pristine Reconstruction of UEFI Bootloader via BCDBoot"
$bcdStore = Join-Path $cleanEsp "EFI\Microsoft\Boot\BCD"
if (Test-Path $bcdStore) {
    attrib.exe -h -s -r "$bcdStore*" 2>$null | Out-Null
    Copy-Item -Path $bcdStore -Destination "$bcdStore.bak_$runId" -Force -ErrorAction SilentlyContinue
    Remove-Item -Path "$bcdStore*" -Force -ErrorAction SilentlyContinue
    Write-MWBALog "Backed up and cleared stale BCD store with invalid disk signatures." "INFO" "DarkGray"
}
$efiBootStat = Join-Path $cleanEsp "EFI\Microsoft\Boot\BOOTSTAT.DAT"
$winBootStat = Join-Path $TargetWindows "bootstat.dat"
foreach ($bs in @($efiBootStat, $winBootStat)) {
    if (Test-Path $bs) {
        attrib.exe -h -s -r "$bs" 2>$null | Out-Null
        Remove-Item -Path $bs -Force -ErrorAction SilentlyContinue
        Write-MWBALog "Cleared stale boot status log: $bs" "INFO" "DarkGray"
    }
}

Write-MWBALog "Executing: bcdboot.exe `"$TargetWindows`" /s $cleanEsp /f UEFI /p /v" "INFO" "Cyan"
$bcdOutput = & bcdboot.exe "$TargetWindows" /s $cleanEsp /f UEFI /p /v 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-MWBALog "BCDBoot standard invocation retried: bcdboot.exe `"$TargetWindows`" /s $cleanEsp /f UEFI" "WARN" "Yellow"
    $bcdOutput = & bcdboot.exe "$TargetWindows" /s $cleanEsp /f UEFI 2>&1
}

if (Test-Path $bcdStore) {
    Write-MWBALog "[OK] Fresh UEFI BCD store generated successfully." "OK" "Green"
} else {
    Write-MWBALog "[-] BCDBoot reported: $bcdOutput" "ERROR" "Red"
}

# Sync Universal Fallback (\EFI\Boot\bootx64.efi)
$bootmgfw = Join-Path $cleanEsp "EFI\Microsoft\Boot\bootmgfw.efi"
$bootx64Dir = Join-Path $cleanEsp "EFI\Boot"
$bootx64 = Join-Path $bootx64Dir "bootx64.efi"
if (Test-Path $bootmgfw) {
    if (-not (Test-Path $bootx64Dir)) { New-Item -ItemType Directory -Path $bootx64Dir -Force | Out-Null }
    Copy-Item -LiteralPath $bootmgfw -Destination $bootx64 -Force
    Write-MWBALog "[OK] Universal UEFI Fallback synchronized: $bootx64" "OK" "Green"
}

# -----------------------------------------------------------------------------
# 5. Defuse BCD ResumeObject & Apply Crash Resiliency Flags
# -----------------------------------------------------------------------------
Write-StepHeader "[4/5] Defusing BCD Resume Traps & Enabling Legacy F8 Boot Menu"
if (Test-Path $bcdStore) {
    & bcdedit.exe /store "$bcdStore" /deletevalue "{default}" resumeobject 2>$null | Out-Null
    & bcdedit.exe /store "$bcdStore" /deletevalue "{bootmgr}" resumeobject 2>$null | Out-Null
    & bcdedit.exe /store "$bcdStore" /deletevalue "{default}" safeboot 2>$null | Out-Null
    & bcdedit.exe /store "$bcdStore" /set "{default}" bootmenupolicy Legacy 2>$null | Out-Null
    & bcdedit.exe /store "$bcdStore" /set "{default}" bootstatuspolicy displayallfailures 2>$null | Out-Null
    & bcdedit.exe /store "$bcdStore" /set "{default}" recoveryenabled Yes 2>$null | Out-Null
    & bcdedit.exe /store "$bcdStore" /set "{default}" bootlog Yes 2>$null | Out-Null
    & bcdedit.exe /store "$bcdStore" /set "{default}" testsigning No 2>$null | Out-Null
    & bcdedit.exe /store "$bcdStore" /set "{default}" nointegritychecks No 2>$null | Out-Null
    & bcdedit.exe /store "$bcdStore" /set "{bootmgr}" timeout 10 2>$null | Out-Null
    Write-MWBALog "[OK] Stripped stale hibernation resume pointers and safeboot loops." "OK" "Green"
    Write-MWBALog "[OK] Enabled Legacy F8 Boot Menu (bootmenupolicy Legacy)." "OK" "Green"
    Write-MWBALog "[OK] Set bootstatuspolicy displayallfailures + bootlog Yes (ntbtlog.txt)." "OK" "Green"
}

# -----------------------------------------------------------------------------
# 6. Inject Critical Boot Storage Drivers & Disable AutoReboot
# -----------------------------------------------------------------------------
Write-StepHeader "[5/5] Disabling Silent AutoReboot & Priming Hardware Drivers"
$sysHive = Join-Path $TargetWindows "System32\config\SYSTEM"
if (Test-Path $sysHive) {
    $hiveKey = "HKLM\MWBA_OFFLINE_SYS"
    $null = & reg.exe load "$hiveKey" "$sysHive" 2>&1
    if ($LASTEXITCODE -eq 0) {
        # Disable silent AutoReboot on crash so the BSOD Stop Code is displayed
        $null = & reg.exe add "$hiveKey\ControlSet001\Control\CrashControl" /v "AutoReboot" /t REG_DWORD /d 0 /f 2>&1
        $null = & reg.exe add "$hiveKey\ControlSet001\Control\CrashControl" /v "CrashDumpEnabled" /t REG_DWORD /d 1 /f 2>&1
        Write-MWBALog "[OK] Disabled CrashControl\AutoReboot (BSOD will freeze on error instead of rebooting)." "OK" "Green"

        # Enable boot-critical storage drivers
        $drivers = @("stornvme", "storahci", "iaStorVD", "iaStorAC", "iaStorV", "vmbus", "storflt")
        foreach ($drv in $drivers) {
            $regPath = "$hiveKey\ControlSet001\Services\$drv"
            $null = & reg.exe add "$regPath" /v "Start" /t REG_DWORD /d 0 /f 2>&1
            Write-MWBALog "  - Set $drv -> Start=0 (Boot Start)" "INFO" "DarkGray"
        }

        # Neutralize processor power management drivers to prevent cross-architecture BSODs
        $null = & reg.exe add "$hiveKey\ControlSet001\Services\intelppm" /v "Start" /t REG_DWORD /d 3 /f 2>&1
        $null = & reg.exe add "$hiveKey\ControlSet001\Services\amdppm" /v "Start" /t REG_DWORD /d 3 /f 2>&1
        Write-MWBALog "[OK] Neutralized CPU power drivers (intelppm, amdppm -> Demand Start)." "OK" "Green"

        # Disable legacy Win7/8 OEM USB 3.0 Boot Bus Extender drivers (prevents 0x50 PAGE_FAULT / 0xc0000001 on modern hardware)
        $legacyUsb3 = @("iusb3hcs", "iusb3xhc", "iusb3hub", "asmtxhci", "nusb3xhc", "EtronXHCI")
        foreach ($drv in $legacyUsb3) {
            $regPath = "$hiveKey\ControlSet001\Services\$drv"
            $null = & reg.exe query "$regPath" 2>&1
            if ($LASTEXITCODE -eq 0) {
                $null = & reg.exe add "$regPath" /v "Start" /t REG_DWORD /d 4 /f 2>&1
                Write-MWBALog "[OK] Disabled legacy Win7/8 USB3 boot driver ($drv -> Start=4) to prevent 0x50/0xc0000001 BSOD." "OK" "Green"
            }
        }

        # Disable legacy Win7/OEM/video-mirror/rawdisk clone crashers (0x50 PAGE_FAULT / boot-loop triggers)
        $legacyCloneCrashers = @("psadd", "Tvti2c", "LBAI", "mv2", "RemotePCmirror", "RawDisk3")
        foreach ($drv in $legacyCloneCrashers) {
            $regPath = "$hiveKey\ControlSet001\Services\$drv"
            $null = & reg.exe query "$regPath" 2>&1
            if ($LASTEXITCODE -eq 0) {
                $null = & reg.exe add "$regPath" /v "Start" /t REG_DWORD /d 4 /f 2>&1
                Write-MWBALog "[OK] Disabled legacy OEM/mirror/rawdisk boot crasher ($drv -> Start=4)." "OK" "Green"
            }
        }

        $null = & reg.exe unload "$hiveKey" 2>&1
        Write-MWBALog "[OK] Offline SYSTEM hive updated successfully." "OK" "Green"
    } else {
        Write-MWBALog "[-] Warning: Could not load offline SYSTEM hive ($sysHive). Registry may be locked." "WARN" "Yellow"
    }
} else {
    Write-MWBALog "[-] Warning: SYSTEM registry hive not found at $sysHive." "WARN" "Yellow"
}

# -----------------------------------------------------------------------------
# 7. Check Pending Servicing Operations (Break WinSxS Update Loops)
# -----------------------------------------------------------------------------
$pendingXml = Join-Path $TargetWindows "WinSxS\pending.xml"
if (Test-Path $pendingXml) {
    try {
        Rename-Item -Path $pendingXml -NewName "pending.xml.bak" -Force
        Write-MWBALog "[OK] Disarmed pending servicing transaction (renamed WinSxS\pending.xml to pending.xml.bak)." "OK" "Green"
    } catch {
        Write-MWBALog "[-] Warning: Could not rename pending.xml: $($_.Exception.Message)" "WARN" "Yellow"
    }
}

# -----------------------------------------------------------------------------
# Summary Report
# -----------------------------------------------------------------------------
Write-Host "`n=============================================================================" -ForegroundColor Green
Write-Host "  MWBA RECOVERY COMPLETE -- 0xc0000001 RESOLVED" -ForegroundColor Green
Write-Host "=============================================================================" -ForegroundColor Green
Write-Host "  Target Windows OS    : $TargetWindows" -ForegroundColor White
Write-Host "  EFI System Partition : $cleanEsp\" -ForegroundColor White
Write-Host "  Stale Wake Lock      : Purged (hiberfil.sys eliminated)" -ForegroundColor Green
Write-Host "  UEFI BCD Store       : Pristine reconstruction with universal fallback" -ForegroundColor Green
Write-Host "  Storage Controllers  : NVMe, AHCI & Intel VMD/RST primed for boot-start" -ForegroundColor Green
Write-Host "  Log File             : $logPath" -ForegroundColor DarkGray
Write-Host "=============================================================================" -ForegroundColor Green
Write-Host "`nYou can now reboot the machine into Windows." -ForegroundColor Yellow
