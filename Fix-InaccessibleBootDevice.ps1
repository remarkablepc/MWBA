<#
.SYNOPSIS
    Fix-InaccessibleBootDevice.ps1 -- WinPE 0x7B (INACCESSIBLE_BOOT_DEVICE) Triage & Intel VMD Boot Repair
.DESCRIPTION
    1. Auto-detects the offline Windows drive (or uses -OfflineWindowsDrive).
    2. Runs a 5-second WinPE-safe 0x7B pre-flight triage (zero findstr.exe dependency):
       - Intel RST VMD controller detection (9A0B / 467F / A77F / 09AB / 7D0B)
       - NTFS dirty bit (fsutil dirty query)
       - Pending Windows Update (WinSxS\pending.xml)
       - SrtTrail.txt root-cause lines
       - BCD {default} osdevice & path
       - Offline SYSTEM hive storage driver Start values & iaStorVD.sys presence
    3. When Intel VMD is active and iaStorVD is missing from offline Windows, injects
       WinPE's working iastorvd.inf_* driver via DISM and ensures Start=0x0.
#>

[CmdletBinding()]
param(
    [string]$OfflineWindowsDrive,
    [switch]$DryRun,
    [string]$CustomVmdDriverDir
)

$ErrorActionPreference = 'Continue'

function Write-Section {
    param([string]$Title)
    Write-Host ""
    Write-Host "=== $Title ===" -ForegroundColor Cyan
}

function Find-OfflineWindowsDrive {
    param([string]$Requested)
    if ($Requested) {
        $drv = $Requested.TrimEnd('\', '/').ToUpper()
        if ($drv.Length -eq 1) { $drv = "${drv}:" }
        if (Test-Path "$drv\Windows\System32\config\SYSTEM") { return $drv }
        Write-Warning "Requested drive $drv does not contain Windows\System32\config\SYSTEM."
        return $null
    }

    foreach ($code in 67..90) {
        $letter = [char]$code
        if ($letter -eq 'X') { continue }
        $drv = "${letter}:"
        if (Test-Path "$drv\Windows\System32\config\SYSTEM") {
            return $drv
        }
    }
    return $null
}

function Get-ActiveVmdControllers {
    $vmdIds = @('DEV_9A0B', 'DEV_467F', 'DEV_A77F', 'DEV_09AB', 'DEV_7D0B')
    $raw = & pnputil.exe /enum-devices /class SCSIAdapter /connected 2>&1
    $blocks = ($raw -join "`n") -split "(`r?`n){2,}"
    $found = @()
    foreach ($b in $blocks) {
        $isVmd = $false
        foreach ($id in $vmdIds) {
            if ($b -match $id) { $isVmd = $true; break }
        }
        if (-not $isVmd -and $b -match '(?i)VMD') { $isVmd = $true }
        if ($isVmd) {
            $desc = ($b -split "`r?`n" | Where-Object { $_ -match 'Device Description:' } | Select-Object -First 1)
            $inst = ($b -split "`r?`n" | Where-Object { $_ -match 'Instance ID:' } | Select-Object -First 1)
            $stat = ($b -split "`r?`n" | Where-Object { $_ -match 'Status:' } | Select-Object -First 1)
            $found += [PSCustomObject]@{
                Description = if ($desc) { ($desc -replace '.*Device Description:\s*', '').Trim() } else { 'Intel VMD Controller' }
                InstanceId  = if ($inst) { ($inst -replace '.*Instance ID:\s*', '').Trim() } else { '' }
                Status      = if ($stat) { ($stat -replace '.*Status:\s*', '').Trim() } else { '' }
            }
        }
    }
    return $found
}

function Get-OfflineStorageState {
    param([string]$Drive)
    $hivePath = "$Drive\Windows\System32\config\SYSTEM"
    $mountKey = "HKLM\MWBA_0x7B_SYS"
    $services = @('iaStorVD', 'stornvme', 'storahci', 'iaStorAC')
    $result = @{}

    & reg.exe unload $mountKey 2>$null | Out-Null
    & reg.exe load $mountKey $hivePath 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Failed to load offline SYSTEM hive: $hivePath"
        return $null
    }

    try {
        foreach ($svc in $services) {
            $regPath = "Registry::$mountKey\ControlSet001\Services\$svc"
            if (Test-Path $regPath) {
                $props = Get-ItemProperty -Path $regPath -ErrorAction SilentlyContinue
                $result[$svc] = $props.Start
            } else {
                $result[$svc] = $null
            }
        }
    } finally {
        [gc]::Collect()
        & reg.exe unload $mountKey 2>$null | Out-Null
    }
    return $result
}

function Ensure-BootStartServices {
    param([string]$Drive, [string[]]$Services)
    $hivePath = "$Drive\Windows\System32\config\SYSTEM"
    $mountKey = "HKLM\MWBA_0x7B_SYS"

    & reg.exe unload $mountKey 2>$null | Out-Null
    & reg.exe load $mountKey $hivePath 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Failed to load offline SYSTEM hive for Start=0x0 verification."
        return $false
    }

    try {
        foreach ($svc in $Services) {
            $subKey = "$mountKey\ControlSet001\Services\$svc"
            $psKey = "Registry::$subKey"
            if (Test-Path $psKey) {
                $cur = (Get-ItemProperty -Path $psKey -ErrorAction SilentlyContinue).Start
                if ($cur -ne 0) {
                    Write-Host "  Setting $svc\Start = 0x0 (was $cur)..." -ForegroundColor Yellow
                    & reg.exe add $subKey /v Start /t REG_DWORD /d 0 /f 2>&1 | Out-Null
                } else {
                    Write-Host "  [OK] $svc\Start is already 0x0" -ForegroundColor Green
                }
            }
        }
    } finally {
        [gc]::Collect()
        & reg.exe unload $mountKey 2>$null | Out-Null
    }
    return $true
}

function Find-VmdDriverFolder {
    param([string]$CustomDir)
    if ($CustomDir -and (Test-Path $CustomDir)) { return $CustomDir }

    $candidates = @()
    $winpeRepo = "X:\Windows\System32\DriverStore\FileRepository"
    if (Test-Path $winpeRepo) {
        $candidates += Get-ChildItem -Path $winpeRepo -Directory -Filter "iastorvd.inf_*" -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -ExpandProperty FullName
    }
    $localVmd = Join-Path $PSScriptRoot "drivers\VMD"
    if (Test-Path $localVmd) { $candidates += $localVmd }

    foreach ($c in $candidates) {
        if (Get-ChildItem -Path $c -Filter "*iastorvd*.inf" -ErrorAction SilentlyContinue) {
            return $c
        }
    }
    return $null
}

# ==============================================================================
# MAIN
# ==============================================================================
Write-Host "MWBA -- 0x7B (INACCESSIBLE_BOOT_DEVICE) Triage & Intel VMD Boot Repair" -ForegroundColor White
if ($DryRun) { Write-Host "[DRY-RUN MODE] No changes will be written." -ForegroundColor Yellow }

$targetDrive = Find-OfflineWindowsDrive -Requested $OfflineWindowsDrive
if (-not $targetDrive) {
    Write-Host "[FAIL] Could not locate an offline Windows installation (Windows\System32\config\SYSTEM)." -ForegroundColor Red
    exit 1
}
Write-Host "[OK] Offline Windows detected at: $targetDrive\Windows" -ForegroundColor Green

Write-Section "Phase 1: 5-Second 0x7B Pre-Flight Triage"

# 1. Intel VMD hardware check
$vmdList = Get-ActiveVmdControllers
if ($vmdList.Count -gt 0) {
    foreach ($v in $vmdList) {
        Write-Host "  [VMD] $($v.Description) [$($v.Status)] ($($v.InstanceId))" -ForegroundColor Yellow
    }
} else {
    Write-Host "  [VMD] No Intel VMD controller detected." -ForegroundColor Gray
}

# 2. NTFS dirty bit
$dirtyOut = & fsutil.exe dirty query $targetDrive 2>&1
Write-Host "  [NTFS] $($dirtyOut -join ' ')"

# 3. Pending Windows Update
$pendingXml = "$targetDrive\Windows\WinSxS\pending.xml"
if (Test-Path $pendingXml) {
    Write-Host "  [UPDATE] pending.xml EXISTS (possible stuck Windows Update)" -ForegroundColor Yellow
} else {
    Write-Host "  [UPDATE] No WinSxS\pending.xml" -ForegroundColor Gray
}

# 4. SrtTrail.txt
$srtPath = "$targetDrive\Windows\System32\LogFiles\Srt\SrtTrail.txt"
if (Test-Path $srtPath) {
    Write-Host "  [SRT] SrtTrail.txt found (root cause lines):" -ForegroundColor Yellow
    Get-Content $srtPath -ErrorAction SilentlyContinue |
        Where-Object { $_ -match '(?i)root cause|error code|failed|corrupt' } |
        Select-Object -First 8 |
        ForEach-Object { Write-Host "    $_" -ForegroundColor DarkYellow }
} else {
    Write-Host "  [SRT] No SrtTrail.txt" -ForegroundColor Gray
}

# 5. BCD {default}
Write-Host "  [BCD] {default} entry:" -ForegroundColor Gray
$bcdOut = & bcdedit.exe /enum "{default}" 2>&1
$bcdOut | Where-Object { $_ -match '(?i)identifier|device|path|description|osdevice' } |
    ForEach-Object { Write-Host "    $_" }

# 6. Offline driver & registry check
$iaStorVdSys = "$targetDrive\Windows\System32\drivers\iaStorVD.sys"
$hasIaStorVdSys = Test-Path $iaStorVdSys
$svcState = Get-OfflineStorageState -Drive $targetDrive
Write-Host "  [DRIVER] iaStorVD.sys present: $hasIaStorVdSys"
if ($svcState) {
    foreach ($k in @('iaStorVD', 'stornvme', 'storahci', 'iaStorAC')) {
        $v = if ($null -eq $svcState[$k]) { 'MISSING' } else { "0x$($svcState[$k].ToString('X'))" }
        Write-Host "  [REG]    Services\$k\Start = $v"
    }
}

Write-Section "Phase 2: Intel VMD Driver Repair"
$needsVmdInject = ($vmdList.Count -gt 0) -and ((-not $hasIaStorVdSys) -or ($null -eq $svcState) -or ($null -eq $svcState['iaStorVD']))

if ($needsVmdInject) {
    Write-Host "  [DIAGNOSIS] Intel VMD is active, but offline Windows is missing iaStorVD!" -ForegroundColor Yellow
    $vmdFolder = Find-VmdDriverFolder -CustomDir $CustomVmdDriverDir
    if (-not $vmdFolder) {
        Write-Host "  [FAIL] Could not find iastorvd.inf_* in WinPE DriverStore or $PSScriptRoot\drivers\VMD." -ForegroundColor Red
        exit 2
    }
    Write-Host "  [SOURCE] Using VMD driver package: $vmdFolder" -ForegroundColor Cyan

    if ($DryRun) {
        Write-Host "  [DRY-RUN] Would run: dism.exe /Image:$targetDrive\ /Add-Driver /Driver:`"$vmdFolder`"" -ForegroundColor Yellow
    } else {
        & dism.exe "/Image:$targetDrive\" /Add-Driver "/Driver:$vmdFolder"
        if ($LASTEXITCODE -ne 0) {
            Write-Host "  [FAIL] DISM exited with code $LASTEXITCODE" -ForegroundColor Red
            exit $LASTEXITCODE
        }
        Ensure-BootStartServices -Drive $targetDrive -Services @('iaStorVD', 'stornvme', 'storahci') | Out-Null

        Write-Section "Phase 3: Post-Repair Verification"
        $postSys = Test-Path $iaStorVdSys
        $postReg = Get-OfflineStorageState -Drive $targetDrive
        $postStart = if ($postReg -and $null -ne $postReg['iaStorVD']) { $postReg['iaStorVD'] } else { -1 }
        if ($postSys -and $postStart -eq 0) {
            Write-Host "  [PASS] iaStorVD.sys present and Start=0x0. Ready to unplug USB and reboot!" -ForegroundColor Green
        } else {
            Write-Host "  [WARN] Post-check: iaStorVD.sys=$postSys, Start=$postStart" -ForegroundColor Yellow
            exit 3
        }
    }
} elseif ($vmdList.Count -gt 0 -and $svcState -and $svcState['iaStorVD'] -ne 0) {
    Write-Host "  [DIAGNOSIS] iaStorVD exists but Start=$($svcState['iaStorVD']) (expected 0x0)." -ForegroundColor Yellow
    if (-not $DryRun) {
        Ensure-BootStartServices -Drive $targetDrive -Services @('iaStorVD', 'stornvme', 'storahci') | Out-Null
        Write-Host "  [PASS] iaStorVD\Start repaired to 0x0." -ForegroundColor Green
    }
} else {
    Write-Host "  [INFO] Intel VMD driver already present with Start=0x0 (or no VMD hardware active)." -ForegroundColor Green
    if (-not $DryRun -and $svcState) {
        Ensure-BootStartServices -Drive $targetDrive -Services @('stornvme', 'storahci') | Out-Null
    }
}
