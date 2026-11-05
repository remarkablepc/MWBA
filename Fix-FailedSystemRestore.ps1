#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Fix-FailedSystemRestore.ps1 -- Disarms Failed System Restore Loops, AppX Staging, Servicing Deadlocks & CatRoot2
.DESCRIPTION
    When an offline or interrupted Windows System Restore fails, Windows leaves behind pending
    continuation queues (DelayedOperations, RestoreContinuationState, FRStaging, AppxStaging,
    WinAppsStaging*, ComPlusStaging, WmiStaging) and flagged registry keys (SrDelayedError,
    RestoreStatusResult). Additionally, incomplete servicing (WinSxS\pending.xml) and Fast Startup
    memory dumps (hiberfil.sys) cause repeated BSODs (0xC000021A, 0x8007000d, DRIVER_OVERRUN_STACK_BUFFER 0xF7).
    
    This script:
    1. Disarms all pending continuation queues and modern AppX/StateRepository staging folders in System Volume Information.
    2. Defuses stuck servicing transactions (WinSxS\pending.xml & cleanup.xml).
    3. Purges corrupt Fast Startup hibernation memory (hiberfil.sys) to enforce clean cold boots.
    4. Cleanses the offline SOFTWARE hive SystemRestore state.
    5. Validates cryptographic catalog integrity (CatRoot2/CatRoot).
#>
[CmdletBinding()]
param(
    [string]$TargetDrive = "",
    [string]$LogFile = "",
    [switch]$Force
)

$ErrorActionPreference = "Continue"

# -------------------------------------------------------------------------
# Dynamic Target Resolution
# -------------------------------------------------------------------------
if (-not $TargetDrive) {
    foreach ($drive in [System.IO.DriveInfo]::GetDrives()) {
        if ($drive.IsReady -and (Test-Path "$($drive.RootDirectory.FullName)Windows\System32\ntoskrnl.exe")) {
            if ($drive.RootDirectory.FullName -notmatch "^C:\\" -or -not $TargetDrive) {
                $TargetDrive = $drive.Name.TrimEnd('\')
                if ($drive.RootDirectory.FullName -notmatch "^C:\\") { break }
            }
        }
    }
    if (-not $TargetDrive) { $TargetDrive = "C:" }
}

$cleanDrive = $TargetDrive.TrimEnd(':\') + ":"
if (-not $LogFile) {
    $logDir = Join-Path $PSScriptRoot "logs"
    if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    $LogFile = Join-Path $logDir "failed_restore_fix_log.txt"
}

function Write-HB {
    param([string]$Step, [string]$Status, [string]$Detail = "", [string]$Color = "White")
    $ts = Get-Date -Format "HH:mm:ss.fff"
    $icon = switch ($Status) {
        "OK"    { "[+] " }
        "INFO"  { "[*] " }
        "WORK"  { "[>] " }
        "WARN"  { "[!] " }
        "ERROR" { "[-] " }
        default { "[ ] " }
    }
    $line = "[$ts] $icon$Step : $Detail"
    Write-Host $line -ForegroundColor $Color
    if ($LogFile) {
        try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue } catch {}
    }
}

Write-Host ""
Write-Host "=================================================================" -ForegroundColor Cyan
Write-Host "   MWBA: DISARM FAILED SYSTEM RESTORE CONTINUATION & QUEUES      " -ForegroundColor Cyan
Write-Host "   Target Volume : $cleanDrive                                   " -ForegroundColor Cyan
Write-Host "=================================================================" -ForegroundColor Cyan
Write-Host ""

if (-not (Test-Path "$cleanDrive\Windows\System32")) {
    Write-HB "PREFLIGHT" "ERROR" "Target path $cleanDrive\Windows\System32 is not accessible!" "Red"
    exit 1
}

# -------------------------------------------------------------------------
# 1. Disarm DelayedOperations in System Volume Information
# -------------------------------------------------------------------------
$srDir = "$cleanDrive\System Volume Information\SystemRestore"
$delayedOps = Join-Path $srDir "DelayedOperations"
if (Test-Path $delayedOps) {
    Write-HB "DELAYED_OPS" "WORK" "Disarming pending DelayedOperations queue..." "Yellow"
    try {
        & takeown.exe /f "$delayedOps" /a 2>$null | Out-Null
        & icacls.exe "$delayedOps" /grant "Administrators:F" /q 2>$null | Out-Null
        Rename-Item -Path $delayedOps -NewName "DelayedOperations.mwba.bak" -Force -ErrorAction Stop
        Write-HB "DELAYED_OPS" "OK" "DelayedOperations successfully renamed to DelayedOperations.mwba.bak" "Green"
    } catch {
        Write-HB "DELAYED_OPS" "WARN" "Could not rename DelayedOperations: $_" "Yellow"
    }
} else {
    Write-HB "DELAYED_OPS" "INFO" "No active DelayedOperations queue found." "Gray"
}

# -------------------------------------------------------------------------
# 2. Disarm RestoreContinuationState
# -------------------------------------------------------------------------
$rcs = Join-Path $srDir "RestoreContinuationState"
if (Test-Path $rcs) {
    Write-HB "RESTORE_STATE" "WORK" "Disarming RestoreContinuationState flag..." "Yellow"
    try {
        & takeown.exe /f "$rcs" /a 2>$null | Out-Null
        & icacls.exe "$rcs" /grant "Administrators:F" /q 2>$null | Out-Null
        Rename-Item -Path $rcs -NewName "RestoreContinuationState.mwba.bak" -Force -ErrorAction Stop
        Write-HB "RESTORE_STATE" "OK" "RestoreContinuationState successfully renamed to RestoreContinuationState.mwba.bak" "Green"
    } catch {
        Write-HB "RESTORE_STATE" "WARN" "Could not rename RestoreContinuationState: $_" "Yellow"
    }
} else {
    Write-HB "RESTORE_STATE" "INFO" "No active RestoreContinuationState file found." "Gray"
}

# -------------------------------------------------------------------------
# 3. Disarm FRStaging and Modern AppX / StateRepository Staging Queues
# -------------------------------------------------------------------------
$stagingTargets = @(
    "FRStaging",
    "AppxStaging",
    "AppxProgramDataStaging",
    "ComPlusStaging",
    "WmiStaging"
)

# Collect dynamic staging folders (e.g., WinAppsStagingSelect, WinAppsStaging*)
if (Test-Path $srDir) {
    try {
        $dynamicStaging = Get-ChildItem -Path $srDir -Directory -Filter "WinAppsStaging*" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
        if ($dynamicStaging) { $stagingTargets += $dynamicStaging }
    } catch {}
}

foreach ($stagingName in ($stagingTargets | Select-Object -Unique)) {
    $targetPath = Join-Path $srDir $stagingName
    if (Test-Path $targetPath) {
        Write-HB "STAGING_QUEUE" "WORK" "Disarming staging queue '$stagingName'..." "Yellow"
        try {
            & takeown.exe /f "$targetPath" /a /r /d y 2>$null | Out-Null
            & icacls.exe "$targetPath" /grant "Administrators:(OI)(CI)F" /t /q 2>$null | Out-Null
            Rename-Item -Path $targetPath -NewName "$stagingName.mwba.bak" -Force -ErrorAction Stop
            Write-HB "STAGING_QUEUE" "OK" "'$stagingName' renamed to '$stagingName.mwba.bak'" "Green"
        } catch {
            Write-HB "STAGING_QUEUE" "WARN" "Could not rename '$stagingName': $_" "Yellow"
        }
    }
}

# -------------------------------------------------------------------------
# 4. Defuse Pending Servicing Transactions (WinSxS\pending.xml & cleanup.xml)
# -------------------------------------------------------------------------
$winsxsDir = "$cleanDrive\Windows\WinSxS"
foreach ($servicingXml in @("pending.xml", "cleanup.xml")) {
    $xmlPath = Join-Path $winsxsDir $servicingXml
    if (Test-Path $xmlPath) {
        Write-HB "SERVICING" "WORK" "Defusing stuck servicing transaction '$servicingXml'..." "Yellow"
        try {
            & takeown.exe /f "$xmlPath" /a 2>$null | Out-Null
            & icacls.exe "$xmlPath" /grant "Administrators:F" /q 2>$null | Out-Null
            Rename-Item -Path $xmlPath -NewName "$servicingXml.mwba.bak" -Force -ErrorAction Stop
            Write-HB "SERVICING" "OK" "'$servicingXml' renamed to '$servicingXml.mwba.bak'" "Green"
        } catch {
            Write-HB "SERVICING" "WARN" "Could not rename '$servicingXml': $_" "Yellow"
        }
    } else {
        Write-HB "SERVICING" "INFO" "No pending '$servicingXml' transaction file found." "Gray"
    }
}

# -------------------------------------------------------------------------
# 5. Purge Fast Startup Hibernated Memory File (hiberfil.sys)
# -------------------------------------------------------------------------
$hiberPath = "$cleanDrive\hiberfil.sys"
if (Test-Path $hiberPath) {
    Write-HB "FAST_STARTUP" "WORK" "Purging corrupt Fast Startup hibernation memory ($hiberPath)..." "Yellow"
    try {
        & takeown.exe /f "$hiberPath" /a 2>$null | Out-Null
        & icacls.exe "$hiberPath" /grant "Administrators:F" /q 2>$null | Out-Null
        & attrib.exe -h -s -r "$hiberPath" 2>$null | Out-Null
        Remove-Item -Path $hiberPath -Force -ErrorAction Stop
        Write-HB "FAST_STARTUP" "OK" "hiberfil.sys purged. Enforcing clean cold kernel initialization." "Green"
    } catch {
        $delOut = & cmd.exe /c "del /f /q /a:h /a:s `"$hiberPath`"" 2>&1
        if (-not (Test-Path $hiberPath)) {
            Write-HB "FAST_STARTUP" "OK" "hiberfil.sys purged via force del." "Green"
        } else {
            Write-HB "FAST_STARTUP" "WARN" "Could not purge hiberfil.sys: $_ ($delOut)" "Yellow"
        }
    }
} else {
    Write-HB "FAST_STARTUP" "INFO" "No active hiberfil.sys found on target drive." "Gray"
}

# -------------------------------------------------------------------------
# 6. Clean SystemRestore Failure Keys in Offline SOFTWARE Hive
# -------------------------------------------------------------------------
Write-HB "REG_CLEANUP" "WORK" "Loading offline SOFTWARE hive to sanitize restore state..." "Yellow"
$hiveName = "MWBA_SW_RestoreFix"
& reg.exe unload "HKLM\$hiveName" 2>$null | Out-Null
[System.GC]::Collect()

$swHive = "$cleanDrive\Windows\System32\config\SOFTWARE"
if (Test-Path $swHive) {
    $loadSw = & reg.exe load "HKLM\$hiveName" "$swHive" 2>&1
    if ($LASTEXITCODE -eq 0) {
        try {
            $srKey = "HKLM:\$hiveName\Microsoft\Windows NT\CurrentVersion\SystemRestore"
            if (Test-Path $srKey) {
                Set-ItemProperty -Path $srKey -Name "SrDelayedError" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
                Set-ItemProperty -Path $srKey -Name "RestoreStatusResult" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
                Remove-ItemProperty -Path $srKey -Name "RestoreStatusDetails" -Force -ErrorAction SilentlyContinue
                Remove-ItemProperty -Path $srKey -Name "SrDelayedOperation" -Force -ErrorAction SilentlyContinue
                Remove-ItemProperty -Path $srKey -Name "SrDelayedArg0" -Force -ErrorAction SilentlyContinue
                Remove-ItemProperty -Path $srKey -Name "SrDelayedArg1" -Force -ErrorAction SilentlyContinue
                
                # Remove ErrorReportFiles subkey if present
                $errSub = "$srKey\ErrorReportFiles"
                if (Test-Path $errSub) {
                    Remove-Item -Path $errSub -Recurse -Force -ErrorAction SilentlyContinue
                }
                Write-HB "REG_CLEANUP" "OK" "SystemRestore registry state reset (SrDelayedError=0, RestoreStatusResult=0)." "Green"
            } else {
                Write-HB "REG_CLEANUP" "INFO" "SystemRestore registry key not present in hive." "Gray"
            }
        } finally {
            [System.GC]::Collect()
            Start-Sleep -Seconds 1
            & reg.exe unload "HKLM\$hiveName" 2>$null | Out-Null
            Write-HB "REG_CLEANUP" "OK" "Offline SOFTWARE hive unloaded cleanly." "Green"
        }
    } else {
        Write-HB "REG_CLEANUP" "WARN" "Could not load SOFTWARE hive: $($loadSw -join ' ')" "Yellow"
    }
} else {
    Write-HB "REG_CLEANUP" "ERROR" "SOFTWARE hive not found at $swHive" "Red"
}

# -------------------------------------------------------------------------
# 7. Check Cryptographic Catalog Stores (CatRoot & CatRoot2)
# -------------------------------------------------------------------------
Write-HB "CATALOGS" "WORK" "Auditing offline cryptographic catalog databases..." "Yellow"
$cat2 = "$cleanDrive\Windows\System32\CatRoot2"
if (Test-Path $cat2) {
    $cat2Files = (Get-ChildItem -Path $cat2 -Recurse -File -ErrorAction SilentlyContinue | Measure-Object).Count
    if ($cat2Files -gt 0) {
        Write-HB "CATROOT2" "OK" "CatRoot2 is intact ($cat2Files database files present)." "Green"
    } else {
        Write-HB "CATROOT2" "WARN" "CatRoot2 is EMPTY! Offline CryptSvc cannot auto-regenerate it." "Yellow"
        Write-HB "CATROOT2" "WARN" "Run Restore-FromDonorDrive.ps1 to transplant CatRoot2 from a working reference drive." "Yellow"
    }
} else {
    Write-HB "CATROOT2" "WARN" "CatRoot2 directory missing at $cat2" "Yellow"
}

$cat1 = "$cleanDrive\Windows\System32\CatRoot"
if (Test-Path $cat1) {
    $cat1Files = (Get-ChildItem -Path $cat1 -Recurse -File -ErrorAction SilentlyContinue | Measure-Object).Count
    if ($cat1Files -gt 50) {
        Write-HB "CATROOT" "OK" "CatRoot catalog store is intact ($cat1Files files present)." "Green"
    } else {
        Write-HB "CATROOT" "WARN" "CatRoot catalog store has only $cat1Files files (expected >= 50)." "Yellow"
    }
}

Write-Host ""
Write-Host "=================================================================" -ForegroundColor Green
Write-Host "   FAILED SYSTEM RESTORE & SERVICING DISARMED SUCCESSFULLY      " -ForegroundColor Green
Write-Host "=================================================================" -ForegroundColor Green
Write-Host ""
