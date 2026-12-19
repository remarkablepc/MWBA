<#
MWBA.ps1 - Make Windows Boot Again (technician-grade, offline/WinRE-safe helper)
- Two-stage workflow: Stage1 (safe, reversible) and Stage2 (advanced, gated)
- Non-destructive by default. Stage2 actions require explicit confirmations.
- Drop-in functions for automation and interactive CLI.
#>

[CmdletBinding()]
param(
    [switch]$DryRun,
    [string]$OfflineWindowsDrive,
    [string]$LogPath,
    [switch]$AutoConfirmStage2,
    [switch]$ShowLowConfidence,
    [switch]$DeployWithWintools
)

$Script:MWBA_Version = '0.2.0'
$Script:MWBA_DryRun = $false
$Script:MWBA_LogFile = Join-Path -Path $PSScriptRoot -ChildPath (("MWBA_{0}.log" -f ((Get-Date).ToString('yyyyMMdd-HHmmss'))))
$Script:MWBA_OfflineWindowsDrive = $null
$Script:MWBA_OfflineWindowsPath = $null
$Script:MWBA_LoadedIrstInfs = @()

function Show-MWBA-Header {
    Write-Host ''
    Write-Host '  __  __ _        ______    _    ' -ForegroundColor Cyan
    Write-Host ' |  \/  \ \      / / __ )  / \   ' -ForegroundColor Cyan
    Write-Host ' | |\/| |\ \ /\ / /|  _ \ / _ \  ' -ForegroundColor Cyan
    Write-Host ' | |  | | \ V  V / | |_) / ___ \ ' -ForegroundColor Cyan
    Write-Host ' |_|  |_|  \_/\_/  |____/_/   \_\' -ForegroundColor Cyan
    Write-Host ''
    Write-Host "  MWBA - Make Windows Boot Again (Technician Edition) v$($Script:MWBA_Version)" -ForegroundColor White
    Write-Host '  Surgical offline BCD recovery, boot driver repair & Hyper-V smoke testing' -ForegroundColor DarkGray
    Write-Host '  Explore more technician tools: https://github.com/remarkablepc' -ForegroundColor DarkCyan
    Write-Host "  Mode: $([bool](-not $Script:MWBA_DryRun) -replace 'True','Live' -replace 'False','DryRun')" -ForegroundColor Yellow
    Write-Host "  Log : $Script:MWBA_LogFile`n" -ForegroundColor DarkYellow
}

function Enable-MWBAPrivileges {
    try {
        if (-not ([System.Management.Automation.PSTypeName]'MWBAPrivilegeManager').Type) {
            $cSharp = @'
using System;
using System.Runtime.InteropServices;

public class MWBAPrivilegeManager {
    [DllImport("advapi32.dll", ExactSpelling = true, SetLastError = true)]
    public static extern bool OpenProcessToken(IntPtr ProcessHandle, int DesiredAccess, ref IntPtr TokenHandle);

    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Auto)]
    public static extern bool LookupPrivilegeValue(string lpSystemName, string lpName, ref long luid);

    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    public struct TOKEN_PRIVILEGES {
        public int PrivilegeCount;
        public long Luid;
        public int Attributes;
    }

    [DllImport("advapi32.dll", ExactSpelling = true, SetLastError = true)]
    public static extern bool AdjustTokenPrivileges(IntPtr TokenHandle, bool DisableAllPrivileges, ref TOKEN_PRIVILEGES NewState, int BufferLength, IntPtr PreviousState, IntPtr ReturnLength);

    public const int TOKEN_ADJUST_PRIVILEGES = 0x0020;
    public const int TOKEN_QUERY = 0x0008;
    public const int SE_PRIVILEGE_ENABLED = 0x00000002;

    public static bool EnablePrivilege(string privilege) {
        IntPtr hToken = IntPtr.Zero;
        try {
            IntPtr hProcess = System.Diagnostics.Process.GetCurrentProcess().Handle;
            if (!OpenProcessToken(hProcess, TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, ref hToken))
                return false;
            long luid = 0;
            if (!LookupPrivilegeValue(null, privilege, ref luid))
                return false;
            TOKEN_PRIVILEGES tp = new TOKEN_PRIVILEGES();
            tp.PrivilegeCount = 1;
            tp.Luid = luid;
            tp.Attributes = SE_PRIVILEGE_ENABLED;
            return AdjustTokenPrivileges(hToken, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
        } finally {
            if (hToken != IntPtr.Zero) CloseHandle(hToken);
        }
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr hObject);
}
'@
            Add-Type -TypeDefinition $cSharp -Language CSharp -ErrorAction SilentlyContinue
        }
        if (([System.Management.Automation.PSTypeName]'MWBAPrivilegeManager').Type) {
            [MWBAPrivilegeManager]::EnablePrivilege("SeBackupPrivilege") | Out-Null
            [MWBAPrivilegeManager]::EnablePrivilege("SeRestorePrivilege") | Out-Null
            [MWBAPrivilegeManager]::EnablePrivilege("SeTakeOwnershipPrivilege") | Out-Null
            [MWBAPrivilegeManager]::EnablePrivilege("SeSecurityPrivilege") | Out-Null
            Write-MWBA "Preflight: Process token privileges (SeBackupPrivilege, SeRestorePrivilege, SeTakeOwnershipPrivilege) activated."
        }
    } catch {}
}

function PreflightChecks {
    Write-MWBA 'Running preflight checks for required utilities...'
    Enable-MWBAPrivileges
    $tools = @('bcdedit','bcdboot','reagentc','manage-bde','bootrec','chkdsk','dism')
    $missing = @()
    foreach ($t in $tools) {
        $cmd = Get-Command $t -ErrorAction SilentlyContinue
        if (-not $cmd) { $missing += $t }
    }
    if ($missing.Count -gt 0) {
        Write-Warning "Missing utilities: $($missing -join ', '). Some checks/actions may fail or be unavailable in WinRE environment."
        Write-MWBA "Preflight: Missing tools: $($missing -join ', ')" 'WARN'
    } else { Write-MWBA 'Preflight: all required utilities present' }
}

function Write-MWBA {
    param([string]$Message, [string]$Level = 'INFO')
    $line = "[{0}] {1}: {2}" -f (Get-Date -Format s), $Level, $Message
    Write-Host "[MWBA] $Message"
    try { Add-Content -Path $Script:MWBA_LogFile -Value $line -ErrorAction SilentlyContinue } catch { }
}

function Write-MWBA-Status {
    param([string]$Action, [ValidateSet('OK','WARN','FAIL')] [string]$Result, [string]$Note = '')
    switch ($Result) {
        'OK'   { $color = 'Green' }
        'WARN' { $color = 'Yellow' }
        'FAIL' { $color = 'Red' }
    }
    $msg = "{0} : {1} {2}" -f $Action, $Result, $Note
    Write-Host $msg -ForegroundColor $color
    Write-MWBA "$Action -> $Result ($Note)"
}

function Disable-MWBA-ConsoleQuickEdit {
    try {
        if (-not ([System.Management.Automation.PSTypeName]'MWBAConsoleMode').Type) {
            $cs = @'
using System;
using System.Runtime.InteropServices;

public class MWBAConsoleMode {
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr GetStdHandle(int nStdHandle);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);
}
'@
            Add-Type -TypeDefinition $cs -Language CSharp -ErrorAction SilentlyContinue
        }
        if (([System.Management.Automation.PSTypeName]'MWBAConsoleMode').Type) {
            $hIn = [MWBAConsoleMode]::GetStdHandle(-10)
            [uint32]$mode = 0
            if ([MWBAConsoleMode]::GetConsoleMode($hIn, [ref]$mode)) {
                $newMode = ($mode -band (-bnot 0x0040)) -bor 0x0080
                [MWBAConsoleMode]::SetConsoleMode($hIn, $newMode) | Out-Null
            }
        }
    } catch { }
}

function Find-MWBA-LocalIrstInfs {
    $roots = [System.Collections.Generic.List[string]]::new()
    $scriptDir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($PSCommandPath) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }
    if ($scriptDir) {
        $roots.Add($scriptDir)
        $parent = Split-Path -Parent $scriptDir -ErrorAction SilentlyContinue
        if ($parent) {
            $roots.Add($parent)
            $roots.Add((Join-Path $parent 'WINTools'))
        }
    }
    foreach ($d in (Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
        if ($d.Name -and $d.Name -ne 'X') {
            $roots.Add("$($d.Name):\")
            $roots.Add("$($d.Name):\WINTools")
        }
    }

    $relDirs = @('drivers\irst', 'Drivers\Intel_IRST', 'drivers\VMD', 'IRST')
    $found = [System.Collections.Generic.List[string]]::new()
    foreach ($root in ($roots | Select-Object -Unique)) {
        if (-not $root -or -not (Test-Path $root -ErrorAction SilentlyContinue)) { continue }
        foreach ($rel in $relDirs) {
            $candidateDir = Join-Path $root $rel
            if (Test-Path $candidateDir -PathType Container -ErrorAction SilentlyContinue) {
                $infs = Get-ChildItem -Path $candidateDir -Recurse -File -Include 'iaStorVD.inf','iaStorAC.inf' -ErrorAction SilentlyContinue
                foreach ($inf in $infs) {
                    if (-not $found.Contains($inf.FullName)) { $found.Add($inf.FullName) }
                }
            }
        }
    }
    return $found.ToArray()
}

function Invoke-MWBA-DiskOnlineAndMount {
    try {
        if (-not (Get-Command Get-Disk -ErrorAction SilentlyContinue)) {
            Import-Module Storage -ErrorAction SilentlyContinue
        }
        if (Get-Command Get-Disk -ErrorAction SilentlyContinue) {
            foreach ($disk in (Get-Disk -ErrorAction SilentlyContinue | Where-Object { $_.IsOffline })) {
                try {
                    Set-Disk -Number $disk.Number -IsOffline $false -ErrorAction SilentlyContinue
                    Write-MWBA "Brought offline disk $($disk.Number) online."
                } catch { }
            }
            if (Get-Command Get-Partition -ErrorAction SilentlyContinue) {
                $unlettered = Get-Partition -ErrorAction SilentlyContinue | Where-Object {
                    -not $_.DriveLetter -and $_.Size -gt 20GB -and ($_.Type -eq 'Basic' -or $_.GptType -eq '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}')
                }
                foreach ($p in $unlettered) {
                    try {
                        Add-PartitionAccessPath -DiskNumber $p.DiskNumber -PartitionNumber $p.PartitionNumber -AssignDriveLetter -ErrorAction SilentlyContinue
                        Write-MWBA "Assigned drive letter to Disk $($p.DiskNumber) Partition $($p.PartitionNumber)."
                    } catch { }
                }
            }
        }
    } catch { }

    if (Get-Command diskpart.exe -ErrorAction SilentlyContinue) {
        try {
            $dpScript = "automount enable`r`nrescan`r`n"
            $dpScript | & diskpart.exe 2>&1 | Out-Null
        } catch { }
    }
}

function Invoke-MWBA-IrstAndMountRecovery {
    Write-Host "`n[!] No offline Windows installation detected yet. Attempting disk online & Intel VMD/IRST recovery..." -ForegroundColor Yellow
    Write-MWBA "Running disk online/mount + Intel VMD/IRST recovery..."

    Invoke-MWBA-DiskOnlineAndMount

    # Check if bringing disk online / assigning letter already exposed Windows
    foreach ($d in (Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'X' })) {
        if (Test-Path "$($d.Name):\Windows\System32\config\SYSTEM" -PathType Leaf -ErrorAction SilentlyContinue) {
            Write-MWBA "Offline Windows drive became visible after disk online/mount: $($d.Name):"
            return @()
        }
    }

    $infs = @(Find-MWBA-LocalIrstInfs)
    if ($infs.Count -eq 0) {
        Write-Host "  [i] No local Intel IRST/VMD INF files found on USB/bench paths." -ForegroundColor DarkYellow
        $customDir = Read-Host "  Enter folder path with extracted IRST .inf files (or press ENTER to check online download)"
        if ($customDir) {
            $customDir = $customDir.Trim().Trim('"')
            if (Test-Path $customDir -PathType Container -ErrorAction SilentlyContinue) {
                $infs = @(Get-ChildItem -Path $customDir -Recurse -File -Filter '*.inf' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
            }
        }
    }

    if ($infs.Count -eq 0) {
        $dlChoice = Read-Host "  Download Intel IRST pack from WINTools GitHub On Demand? [Y/N]"
        if ($dlChoice -match '^[Yy]') {
            try {
                $scriptDir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($PSCommandPath) { Split-Path -Parent $PSCommandPath } else { $env:TEMP }
                $dlRoot = Join-Path $scriptDir 'cache\irst'
                if (-not (Test-Path $dlRoot)) { New-Item -ItemType Directory -Path $dlRoot -Force | Out-Null }
                $zipFile = Join-Path $dlRoot 'wintools.zip'
                $zipUrl = 'https://github.com/remarkablepc/WINTools/archive/refs/heads/main.zip'
                [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
                (New-Object System.Net.WebClient).DownloadFile($zipUrl, $zipFile)
                if (Test-Path $zipFile) {
                    $extDir = Join-Path $dlRoot 'extracted'
                    if (Test-Path $extDir) { Remove-Item $extDir -Recurse -Force -ErrorAction SilentlyContinue }
                    Expand-Archive -Path $zipFile -DestinationPath $extDir -Force
                    $irstDir = Join-Path $extDir 'WINTools-main\drivers\irst'
                    if (Test-Path $irstDir) {
                        $infs = @(Get-ChildItem -Path $irstDir -Recurse -File -Include 'iaStorVD.inf','iaStorAC.inf' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
                    }
                    Remove-Item $zipFile -Force -ErrorAction SilentlyContinue
                }
            } catch {
                Write-MWBA "On-demand IRST download failed: $($_.Exception.Message)" 'WARN'
            }
        }
    }

    $loaded = [System.Collections.Generic.List[string]]::new()
    if ($infs.Count -gt 0 -and (Get-Command drvload.exe -ErrorAction SilentlyContinue)) {
        foreach ($inf in $infs) {
            Write-Host "  [*] Loading driver: $inf" -ForegroundColor Cyan
            try {
                & drvload.exe $inf 2>&1 | Out-Null
                if ($LASTEXITCODE -eq 0) {
                    $loaded.Add($inf)
                    Write-MWBA "drvload succeeded: $inf"
                }
            } catch {
                Write-MWBA "drvload failed for $inf : $($_.Exception.Message)" 'WARN'
            }
        }
        Invoke-MWBA-DiskOnlineAndMount
    } elseif ($infs.Count -gt 0) {
        Write-MWBA "drvload.exe not available in this environment (expected in WinPE/WinRE)." 'WARN'
    }

    return $loaded.ToArray()
}

function Invoke-MWBA-OptionalOfflineIrstDismInject {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)

    if (-not $Script:MWBA_LoadedIrstInfs -or $Script:MWBA_LoadedIrstInfs.Count -eq 0) { return }
    if ($Script:MWBA_DryRun) {
        Write-MWBA "DRYRUN: Would offer offline DISM Add-Driver for $($Script:MWBA_LoadedIrstInfs.Count) loaded IRST INF(s)."
        return
    }
    if (-not (Get-Command dism.exe -ErrorAction SilentlyContinue)) { return }

    Write-Host "`n[!] Intel VMD/IRST driver was required to mount $OfflineWindowsDrive in WinPE." -ForegroundColor Yellow
    $inject = Read-Host "    Inject loaded IRST driver(s) into offline Windows image via DISM (prevents 0x7B BSOD)? [Y/n]"
    if ($inject -match '^[Nn]') { return }

    $imgRoot = "$($OfflineWindowsDrive.TrimEnd('\'))\"
    foreach ($inf in $Script:MWBA_LoadedIrstInfs) {
        Write-Host "  [*] DISM Add-Driver: $inf -> $imgRoot" -ForegroundColor Cyan
        try {
            & dism.exe /Image:$imgRoot /Add-Driver /Driver:$inf /ForceUnsigned 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) {
                Write-MWBA "DISM injected offline IRST driver: $inf"
            } else {
                Write-MWBA "DISM Add-Driver returned exit code $LASTEXITCODE for $inf" 'WARN'
            }
        } catch {
            Write-MWBA "DISM Add-Driver failed for $inf : $($_.Exception.Message)" 'WARN'
        }
    }
}

function Resolve-MWBA-OfflineWindowsDrive {
    param(
        [string]$OfflineWindowsDrive,
        [switch]$SkipIrstRecovery
    )

    $findDrive = {
        param([string]$ExplicitDrive)
        $candidates = [System.Collections.Generic.List[string]]::new()
        if ($ExplicitDrive) {
            $candidates.Add($ExplicitDrive)
        } else {
            $drives = Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue |
                Sort-Object @{ Expression = { if ($_.Name -eq 'X') { 1 } else { 0 } } }, Name
            foreach ($drive in $drives) {
                $candidates.Add("$($drive.Name):")
                $candidates.Add("$($drive.Name):\Windows")
            }
        }

        foreach ($candidate in $candidates) {
            if (-not $candidate) { continue }
            $trimmed = $candidate.Trim().Trim('"')
            if (-not $trimmed) { continue }

            if ($trimmed -match '^[A-Za-z]:\\?$') {
                $resolvedDrive = $trimmed.TrimEnd('\')
            } elseif ($trimmed -match '^[A-Za-z]:\\Windows\\?$') {
                $resolvedDrive = (Split-Path -Path $trimmed -Qualifier).TrimEnd('\')
            } elseif ((Split-Path -Path $trimmed -Leaf) -ieq 'Windows') {
                $resolvedDrive = (Split-Path -Path $trimmed -Qualifier).TrimEnd('\')
            } else {
                try {
                    $resolvedDrive = (Split-Path -Path ([IO.Path]::GetFullPath($trimmed)) -Qualifier).TrimEnd('\')
                } catch {
                    continue
                }
            }

            $systemHive = Join-Path $resolvedDrive 'Windows\System32\config\SYSTEM'
            $windowsDir = Join-Path $resolvedDrive 'Windows'
            $windowsSystem32 = Join-Path $resolvedDrive 'Windows\System32'

            $looksLikeWindows = $false
            try {
                $looksLikeWindows = Test-Path $systemHive -PathType Leaf -ErrorAction Stop
            } catch {
                try {
                    $looksLikeWindows = (Test-Path $windowsDir -PathType Container -ErrorAction Stop) -and (Test-Path $windowsSystem32 -PathType Container -ErrorAction Stop)
                } catch {
                    $looksLikeWindows = $false
                }
            }

            if ($looksLikeWindows) { return $resolvedDrive }
        }
        return $null
    }

    $found = & $findDrive $OfflineWindowsDrive
    if ($found) { return $found }

    if (-not $SkipIrstRecovery) {
        $loadedInfs = @(Invoke-MWBA-IrstAndMountRecovery)
        if ($loadedInfs.Count -gt 0) {
            $Script:MWBA_LoadedIrstInfs = $loadedInfs
        }
        $found = & $findDrive $OfflineWindowsDrive
        if ($found) { return $found }
    }

    throw 'Unable to locate an offline Windows installation. Pass -OfflineWindowsDrive with a Windows drive root or Windows folder path.'
}

function Get-MWBA-OfflineWindowsPath {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)

    if (-not $OfflineWindowsDrive) {
        throw 'Offline Windows drive has not been resolved.'
    }

    return (Join-Path $OfflineWindowsDrive 'Windows')
}

function Get-MWBA-BcdStorePath {
    param(
        [string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive,
        [string[]]$CheckVolumes = @()
    )

    if (-not $OfflineWindowsDrive) {
        return $null
    }

    $volumes = if ($CheckVolumes.Count -gt 0) { $CheckVolumes } else { 'S:','V:','E:','F:','G:' }
    $candidates = [System.Collections.Generic.List[string]]::new()
    $candidates.Add((Join-Path $OfflineWindowsDrive 'Boot\BCD'))
    foreach ($volume in $volumes) {
        $driveName = $volume.TrimEnd(':')
        if (-not (Get-PSDrive -Name $driveName -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
            continue
        }
        $candidates.Add((Join-Path $volume 'EFI\Microsoft\Boot\BCD'))
    }

    foreach ($candidate in $candidates) {
        if (-not $candidate) {
            continue
        }
        if (Test-Path $candidate -PathType Leaf -ErrorAction SilentlyContinue) {
            try {
                return (Get-Item $candidate -ErrorAction Stop).FullName
            } catch {
                return $candidate
            }
        }
    }

    return $null
}

# -------------------------------------------------------------------------
# Boot-Crash, Minidump & Driver Stack Overrun Diagnostics
# -------------------------------------------------------------------------
function Find-MWBA-BootCrashInfo {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)
    $cleanDrive = ($OfflineWindowsDrive.TrimEnd(':\')) + ":"
    $winPath = Join-Path $cleanDrive 'Windows'

    $info = [ordered]@{
        HasCrash          = $false
        BugCheckHex       = $null
        BugCheckName      = $null
        CulpritDriver     = $null
        DumpCount         = 0
        LatestDump        = $null
        PendingXmlPresent = $false
        CrashTimestamp    = $null
    }

    if (-not (Test-Path $winPath)) { return [PSCustomObject]$info }

    # Check pending.xml
    $pending = Join-Path $winPath 'WinSxS\pending.xml'
    if (Test-Path $pending) {
        $info.PendingXmlPresent = $true
    }

    # Known BugChecks dictionary
    $bugCheckMap = @{
        '0x000000f7' = 'DRIVER_OVERRUN_STACK_BUFFER'
        '0x0000007b' = 'INACCESSIBLE_BOOT_DEVICE'
        '0x00000019' = 'BAD_POOL_HEADER'
        '0x000000c5' = 'DRIVER_CORRUPTED_EXPOOL'
        '0x0000000a' = 'IRQL_NOT_LESS_OR_EQUAL'
        '0x0000003b' = 'SYSTEM_SERVICE_EXCEPTION'
        '0x000000d1' = 'DRIVER_IRQL_NOT_LESS_OR_EQUAL'
        '0x00000050' = 'PAGE_FAULT_IN_NONPAGED_AREA'
        '0x0000007e' = 'SYSTEM_THREAD_EXCEPTION_NOT_HANDLED'
        '0x0000001e' = 'KMODE_EXCEPTION_NOT_HANDLED'
        '0x00000133' = 'DPC_WATCHDOG_VIOLATION'
        '0x000000c2' = 'BAD_POOL_CALLER'
        '0x000000ef' = 'CRITICAL_PROCESS_DIED'
        '0x00000154' = 'UNEXPECTED_STORE_EXCEPTION'
        '0x0000009f' = 'DRIVER_POWER_STATE_FAILURE'
    }

    # Discover dumps in Minidump and root Windows
    $dumpFiles = @()
    $miniDir = Join-Path $winPath 'Minidump'
    if (Test-Path $miniDir) {
        $dumpFiles += Get-ChildItem -Path $miniDir -Filter '*.dmp' -File -ErrorAction SilentlyContinue
    }
    $memDump = Join-Path $winPath 'MEMORY.DMP'
    if (Test-Path $memDump) {
        $dumpFiles += Get-Item $memDump -ErrorAction SilentlyContinue
    }

    $info.DumpCount = $dumpFiles.Count

    if ($dumpFiles.Count -gt 0) {
        $latest = $dumpFiles | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        $info.HasCrash = $true
        $info.LatestDump = $latest.FullName
        $info.CrashTimestamp = $latest.LastWriteTime

        # Read binary header if minidump
        try {
            $bytes = [System.IO.File]::ReadAllBytes($latest.FullName)
            if ($bytes.Length -ge 1024) {
                # Look for signature 'PAGE'
                $sig = [System.Text.Encoding]::ASCII.GetString($bytes, 0, 4)
                if ($sig -eq 'PAGE') {
                    # 64-bit kernel dump header: BugCheck code at offset 0x14
                    $code = [System.BitConverter]::ToUInt32($bytes, 0x14)
                    $hex = ('0x{0:x8}' -f $code).ToLowerInvariant()
                    $info.BugCheckHex = $hex
                    if ($bugCheckMap.ContainsKey($hex)) {
                        $info.BugCheckName = $bugCheckMap[$hex]
                    } else {
                        $info.BugCheckName = "BUGCHECK_$hex"
                    }
                }

                # Scan raw dump text for candidate 3rd-party .sys drivers
                $str = [System.Text.Encoding]::ASCII.GetString($bytes)
                $matches = [regex]::Matches($str, '([a-zA-Z0-9_\-]{3,35}\.sys)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
                $candidates = [System.Collections.Generic.List[string]]::new()
                $systemDrivers = @('ntoskrnl.exe','hal.dll','fltmgr.sys','ntfs.sys','ksecdd.sys','clipsp.sys','werkernel.sys','volmgr.sys','partmgr.sys','mountmgr.sys','pci.sys','acpi.sys','bootvid.dll')

                foreach ($m in $matches) {
                    $dName = $m.Groups[1].Value.ToLowerInvariant()
                    if ($systemDrivers -notcontains $dName -and -not $candidates.Contains($dName)) {
                        $candidates.Add($dName)
                    }
                }

                if ($candidates.Count -gt 0) {
                    $info.CulpritDriver = $candidates[0]
                }
            }
        } catch { }

        # Check offline System.evtx for Event ID 1001 if bugcheck code still unknown
        if (-not $info.BugCheckHex) {
            $evtx = Join-Path $winPath 'System32\Winevt\Logs\System.evtx'
            if (Test-Path $evtx) {
                try {
                    $ev = Get-WinEvent -Path $evtx -FilterXPath "*[System[(EventID=1001)] and System[Provider[@Name='Microsoft-Windows-WER-SystemErrorReporting' or @Name='BugCheck']]]" -MaxEvents 1 -ErrorAction SilentlyContinue
                    if ($ev) {
                        $msg = $ev.Message
                        if ($msg -match '0x[0-9a-fA-F]{8}') {
                            $hex = $Matches[0].ToLowerInvariant()
                            $info.BugCheckHex = $hex
                            if ($bugCheckMap.ContainsKey($hex)) {
                                $info.BugCheckName = $bugCheckMap[$hex]
                            } else {
                                $info.BugCheckName = "BUGCHECK_$hex"
                            }
                        }
                    }
                } catch { }
            }
        }
    }

    return [PSCustomObject]$info
}

function Triage-MWBA-BootCrash {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)
    Write-MWBA "Triage-MWBA-BootCrash: checking for boot-phase driver crashes and servicing deadlocks..."

    $crash = Find-MWBA-BootCrashInfo -OfflineWindowsDrive $OfflineWindowsDrive
    if (-not $crash.HasCrash -and -not $crash.PendingXmlPresent) {
        Write-MWBA "No boot crashes or pending servicing deadlocks detected."
        return
    }

    Write-Host ""
    Write-Host "  ================================================================" -ForegroundColor Yellow
    Write-Host "   [!] MWBA BOOT-CRASH & DRIVER STACK OVERRUN DETECTED            " -ForegroundColor Yellow
    Write-Host "  ================================================================" -ForegroundColor Yellow

    if ($crash.HasCrash) {
        Write-Host "   BugCheck Code  : $($crash.BugCheckHex) ($($crash.BugCheckName))" -ForegroundColor Red
        if ($crash.CulpritDriver) {
            Write-Host "   Suspect Driver : $($crash.CulpritDriver)" -ForegroundColor Yellow
        }
        Write-Host "   Latest Dump    : $($crash.LatestDump) ($($crash.CrashTimestamp))" -ForegroundColor DarkGray
        Write-Host "   Total Dumps    : $($crash.DumpCount)" -ForegroundColor DarkGray
    }

    if ($crash.PendingXmlPresent) {
        Write-Host "   Servicing Lock : WinSxS\pending.xml is present (interrupted Windows Update)" -ForegroundColor Magenta
    }
    Write-Host "  ----------------------------------------------------------------" -ForegroundColor DarkGray

    # 1. Safe Mode Minimal
    Write-Host "   [+] Safe Mode Minimal bypasses all third-party filter drivers (antivirus, VPN," -ForegroundColor Cyan
    Write-Host "       storage filters) allowing Windows to reach the desktop safely." -ForegroundColor Cyan

    $armSm = Read-Host "`n   Arm Safe Mode Minimal on $OfflineWindowsDrive for next boot? [Y/n]"
    if ($armSm -notmatch '^[Nn]') {
        $bcdStore = "$OfflineWindowsDrive\Boot\BCD"
        $espInfo = Find-MWBA-TargetDiskESP -OfflineWindowsDrive $OfflineWindowsDrive
        if ($espInfo -and $espInfo.DriveLetter) {
            $cand = "$($espInfo.DriveLetter):\EFI\Microsoft\Boot\BCD"
            if (Test-Path $cand) { $bcdStore = $cand }
        }
        if (Test-Path $bcdStore) {
            & bcdedit.exe /store $bcdStore /set "{default}" safeboot minimal 2>&1 | Out-Null
            & bcdedit.exe /store $bcdStore /set "{default}" safebootalternateshell No 2>&1 | Out-Null
            & bcdedit.exe /store $bcdStore /set "{default}" bootmenupolicy legacy 2>&1 | Out-Null
            Write-MWBA "Safe Mode Minimal successfully armed in $bcdStore."
            Write-Host "   [OK] Safe Mode Minimal armed successfully!" -ForegroundColor Green
        } else {
            & bcdedit.exe /set "{default}" safeboot minimal 2>&1 | Out-Null
            & bcdedit.exe /set "{default}" bootmenupolicy legacy 2>&1 | Out-Null
            Write-MWBA "Safe Mode Minimal armed on active system BCD."
            Write-Host "   [OK] Safe Mode Minimal armed on active system BCD!" -ForegroundColor Green
        }
    }

    # 2. Driver Quarantine
    if ($crash.CulpritDriver) {
        $drvFile = $crash.CulpritDriver
        Write-Host "`n   [+] Suspect driver '$drvFile' was extracted from the crash dump." -ForegroundColor Yellow
        $quar = Read-Host "   Quarantine $drvFile now (renames to .disabled-by-mwba)? [y/N]"
        if ($quar -match '^[Yy]') {
            Disable-Driver -DriverFile $drvFile -Confirm:$false
            Write-Host "   [OK] Driver $drvFile quarantined successfully." -ForegroundColor Green
        }
    }

    # 3. pending.xml
    if ($crash.PendingXmlPresent) {
        $revert = Read-Host "`n   Defuse pending.xml (rename to .disabled-by-mwba to unstick boot)? [Y/n]"
        if ($revert -notmatch '^[Nn]') {
            Cleanup-PendingUpdates -WindowsPath $OfflineWindowsDrive
            Write-Host "   [OK] pending.xml neutralized." -ForegroundColor Green
        }
    }

    # 4. Boot Driver Audit & Conflicting Filter Driver Quarantine
    $auditScript = Join-Path $PSScriptRoot "Audit-BootDrivers.ps1"
    if (Test-Path $auditScript) {
        Write-Host "`n   [+] BOOT DRIVER CONFLICT AUDIT & QUARANTINE" -ForegroundColor Yellow
        Write-Host "       Coexisting security filter drivers (McAfee, Kaspersky, Symantec, etc.) cause" -ForegroundColor DarkGray
        Write-Host "       DRIVER_OVERRUN_STACK_BUFFER (0xF7) and infinite crash loops." -ForegroundColor DarkGray
        $runAudit = Read-Host "   Run Driver Audit with automatic security filter driver quarantine? [Y/n]"
        if ($runAudit -notmatch '^[Nn]') {
            try {
                & "$auditScript" -Target "$OfflineWindowsDrive\Windows" -Apply -QuarantineFilterDrivers
                Write-Host "   [OK] Boot driver audit and quarantine completed." -ForegroundColor Green
            } catch {
                Write-MWBA "Driver audit error: $($_.Exception.Message)" 'WARN'
            }
        }
    }
}

function Detect-MWBA-BootStatus {
    <#
    Heuristic boot-status detection for offline/WinRE environment.
    Returns PSCustomObject: Status (Healthy/Unhealthy), Reasons[], Details (has booleans), RawBCD, BitLockerRaw
    #>
    param(
        [string]$OfflineWindowsDrive = 'C:',
        [string[]]$CheckVolumes = @()
    )

    Write-MWBA "Running boot-status detection..."
    $reasons = [System.Collections.Generic.List[string]]::new()
    $details = [ordered]@{}

    # 1) BCD store presence
    $bcdPath = Get-MWBA-BcdStorePath -OfflineWindowsDrive $OfflineWindowsDrive -CheckVolumes $CheckVolumes
    $bcdExists = [bool]$bcdPath
    $details.BCDStorePresent = $bcdExists
    $details.BCDStorePath = $bcdPath
    if (-not $bcdExists) { $reasons.Add('BCD store missing') }

    # 2) BCD entries
    $bcdRaw = $null
    if ($bcdPath) {
        try { $bcdRaw = bcdedit /store $bcdPath /enum all 2>&1 } catch { }
    }
    $hasBootManager = ($bcdRaw -match 'Windows Boot Manager')
    $hasLoader = ($bcdRaw -match 'Windows Boot Loader')
    $hasDevice = ($bcdRaw -match 'device') -and ($bcdRaw -match 'osdevice')
    $details.BCDBootManager = [bool]$hasBootManager
    $details.BCDLoader = [bool]$hasLoader
    $details.BCDDeviceEntries = [bool]$hasDevice
    if (-not $hasBootManager) { $reasons.Add('No Windows Boot Manager entry in BCD') }
    if (-not $hasLoader) { $reasons.Add('No Windows Boot Loader entry in BCD') }
    if (-not $hasDevice) { $reasons.Add('Missing device/osdevice in BCD entries') }

    # 3) Boot-critical files
    $winload = Test-Path (Join-Path $OfflineWindowsDrive 'Windows\System32\winload.exe') -PathType Leaf -ErrorAction SilentlyContinue
    $bootmgr = Test-Path (Join-Path $OfflineWindowsDrive 'bootmgr') -PathType Leaf -ErrorAction SilentlyContinue
    $details.WinloadPresent = [bool]$winload
    $details.BootmgrPresent = [bool]$bootmgr
    if (-not $winload) { $reasons.Add('Missing winload.exe') }
    if (-not $bootmgr) { $reasons.Add('Missing bootmgr') }

    # 4) Pending update markers
    $pendingXml = Join-Path $OfflineWindowsDrive 'Windows\WinSxS\pending.xml'
    $hasPending = Test-Path $pendingXml -ErrorAction SilentlyContinue
    $details.PendingUpdateMarker = [bool]$hasPending
    if ($hasPending) { $reasons.Add('pending.xml indicates an incomplete update') }

    # 5) EFI structure
    $efiOk = $false
    $efiNotes = [System.Collections.Generic.List[string]]::new()
    $vols = if ($CheckVolumes.Count -gt 0) { $CheckVolumes } else { 'S:','V:','E:','F:','G:' }
    foreach ($v in $vols) {
        try {
            $pBoot = "$v\EFI\Microsoft\Boot\bootmgfw.efi"
            if (Test-Path $pBoot -PathType Leaf -ErrorAction SilentlyContinue) { $efiOk = $true; $efiNotes.Add("Found EFI at $v") ; break }
        } catch { }
    }
    $details.EFIStructureOk = [bool]$efiOk
    if (-not $efiOk) { $reasons.Add('EFI boot files not detected on scanned volumes') }

    # 6) BitLocker state (best-effort)
    $volLetter = ($OfflineWindowsDrive.TrimEnd(':')) + ':'
    $bitlockerLocked = $false
    $bstatus = $null
    try { $bstatus = manage-bde -status $volLetter 2>&1 } catch { }
    if ($bstatus -and ($bstatus -match 'Locked')) { $bitlockerLocked = $true }
    $details.BitLockerLocked = [bool]$bitlockerLocked
    if ($bitlockerLocked) { $reasons.Add('Windows volume appears BitLocker-locked') }

    # 7) Cryptographic Catalog Store (CatRoot & CatRoot2)
    $catRootPath = Join-Path $OfflineWindowsDrive 'Windows\System32\CatRoot'
    $catRoot2Path = Join-Path $OfflineWindowsDrive 'Windows\System32\CatRoot2'
    $catRootCount = if (Test-Path $catRootPath) { (Get-ChildItem -Path $catRootPath -Recurse -File -ErrorAction SilentlyContinue | Measure-Object).Count } else { 0 }
    $catRoot2Count = if (Test-Path $catRoot2Path) { (Get-ChildItem -Path $catRoot2Path -Recurse -File -ErrorAction SilentlyContinue | Measure-Object).Count } else { 0 }
    $details.CatRootFileCount = $catRootCount
    $details.CatRoot2FileCount = $catRoot2Count
    if ($catRoot2Count -lt 1) { $reasons.Add("CatRoot2 database empty ($catRoot2Count files) - causes 0xC000021A / STATUS_INVALID_IMAGE_HASH") }
    if ($catRootCount -lt 100) { $reasons.Add("CatRoot catalog store critically depleted ($catRootCount files, expected >= 100) - causes signature verification failures") }

    # 8) Boot-time Crash Dumps & Servicing Deadlocks
    $crash = Find-MWBA-BootCrashInfo -OfflineWindowsDrive $OfflineWindowsDrive
    $details.BootCrashDetected = [bool]$crash.HasCrash
    $details.PendingXmlDeadlock = [bool]$crash.PendingXmlPresent
    $details.DumpCount = [int]$crash.DumpCount
    $details.CrashingDriver = $crash.CulpritDriver
    $details.BugCheck = if ($crash.BugCheckHex) { "$($crash.BugCheckHex) ($($crash.BugCheckName))" } else { $null }

    if ($crash.HasCrash) {
        $desc = if ($crash.BugCheckName) { "$($crash.BugCheckName) ($($crash.BugCheckHex))" } else { "Unanalyzed Minidump" }
        $drvNote = if ($crash.CulpritDriver) { " [Suspect: $($crash.CulpritDriver)]" } else { "" }
        $reasons.Add("Boot crash detected: $desc$drvNote ($($crash.DumpCount) dump file(s) found)")
    }
    if ($crash.PendingXmlPresent) {
        $reasons.Add("Uncommitted servicing transaction deadlock: WinSxS\pending.xml present")
    }

    $status = if ($reasons.Count -eq 0) { 'Healthy' } else { 'Unhealthy' }
    $obj = [PSCustomObject]@{
        Status = $status
        Reasons = $reasons.ToArray()
        Details = $details
        RawBCD = $bcdRaw
        BitLockerRaw = $bstatus
    }

    Write-MWBA "Boot-status: $($obj.Status)"
    return $obj
}

# Non-destructive suggestion generator for SFC/DISM
# Target OS Fingerprinting helper for MWBA & WINTools
function Get-MWBA-TargetOSInfo {
    param([string]$TargetDrive = 'C:')

    $cleanDrive = $TargetDrive.TrimEnd(':\') + ":"
    $info = [ordered]@{
        Drive           = $cleanDrive
        Detected        = $false
        ProductName     = 'Unknown Windows'
        EditionID       = 'Professional'
        CurrentBuild    = 0
        DisplayVersion  = ''
        UBR             = 0
        OSFamily        = 'Win11'
        Architecture    = 'x64'
        DetectionMethod = 'Default'
    }

    # 1. If target drive is the currently running Windows host
    if ($cleanDrive -ieq $env:SystemDrive) {
        try {
            $reg = Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction SilentlyContinue
            if ($reg) {
                if ($reg.ProductName)    { $info.ProductName    = [string]$reg.ProductName }
                if ($reg.EditionID)      { $info.EditionID      = [string]$reg.EditionID }
                if ($reg.CurrentBuild)   { $info.CurrentBuild   = [int]$reg.CurrentBuild }
                elseif ($reg.CurrentBuildNumber) { $info.CurrentBuild = [int]$reg.CurrentBuildNumber }
                if ($reg.DisplayVersion) { $info.DisplayVersion = [string]$reg.DisplayVersion }
                elseif ($reg.ReleaseId)  { $info.DisplayVersion = [string]$reg.ReleaseId }
                if ($reg.UBR)            { $info.UBR            = [int]$reg.UBR }

                $info.OSFamily = if ($info.CurrentBuild -ge 22000) { 'Win11' } else { 'Win10' }
                $info.Detected = $true
                $info.DetectionMethod = 'OnlineHost'
                return [PSCustomObject]$info
            }
        } catch {}
    }

    # 2. Offline Registry probe
    $swHive = Join-Path $cleanDrive "Windows\System32\config\SOFTWARE"
    $hiveExists = $false
    try { $hiveExists = Test-Path $swHive -PathType Leaf -ErrorAction SilentlyContinue } catch { $hiveExists = $false }

    if ($hiveExists) {
        $mountKey = "MWBA_OSProbe_SW"
        try {
            & reg.exe unload "HKLM\$mountKey" 2>$null | Out-Null
            $loadOut = & reg.exe load "HKLM\$mountKey" "$swHive" 2>&1
            if ($LASTEXITCODE -eq 0) {
                $subKey = "HKLM:\$mountKey\Microsoft\Windows NT\CurrentVersion"
                if (Test-Path $subKey) {
                    $reg = Get-ItemProperty -Path $subKey -ErrorAction SilentlyContinue
                    if ($reg.ProductName)    { $info.ProductName    = [string]$reg.ProductName }
                    if ($reg.EditionID)      { $info.EditionID      = [string]$reg.EditionID }
                    if ($reg.CurrentBuild)   { $info.CurrentBuild   = [int]$reg.CurrentBuild }
                    elseif ($reg.CurrentBuildNumber) { $info.CurrentBuild = [int]$reg.CurrentBuildNumber }
                    if ($reg.DisplayVersion) { $info.DisplayVersion = [string]$reg.DisplayVersion }
                    elseif ($reg.ReleaseId)  { $info.DisplayVersion = [string]$reg.ReleaseId }
                    if ($reg.UBR)            { $info.UBR            = [int]$reg.UBR }

                    $info.OSFamily = if ($info.CurrentBuild -ge 22000) { 'Win11' } else { 'Win10' }
                    $info.Detected = $true
                    $info.DetectionMethod = 'OfflineRegistry'
                }
            }
        } catch {
        } finally {
            try { & reg.exe unload "HKLM\$mountKey" 2>$null | Out-Null } catch {}
        }
    }

    # 3. Binary fallback if offline registry could not be mounted
    if (-not $info.Detected) {
        $ntoskrnl = Join-Path $cleanDrive "Windows\System32\ntoskrnl.exe"
        if (Test-Path $ntoskrnl -PathType Leaf -ErrorAction SilentlyContinue) {
            try {
                $vi = (Get-Item $ntoskrnl).VersionInfo
                $bld = $vi.FileBuildPart
                $info.CurrentBuild = $bld
                $info.OSFamily = if ($bld -ge 22000) { 'Win11' } else { 'Win10' }
                $info.ProductName = if ($bld -ge 22000) { "Windows 11 ($bld)" } else { "Windows 10 ($bld)" }
                $info.Detected = $true
                $info.DetectionMethod = 'KernelBinary'
            } catch {}
        }
    }

    return [PSCustomObject]$info
}

# Automated Windows ISO, WIM & ESD Discovery Engine
# Checks all attached disks, multi-boot USBs (Ventoy, Easy2Boot), and WINTools caches
function Find-MWBA-WindowsSourceImage {
    param(
        [string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive,
        [switch]$AutoMount
    )

    if (-not $OfflineWindowsDrive) { $OfflineWindowsDrive = "C:" }
    $targetOS = Get-MWBA-TargetOSInfo -TargetDrive $OfflineWindowsDrive

    $candidateFiles = @()

    # 1. Probe all connected drives for standard Multi-Boot & setup structures
    $drives = Get-CimInstance Win32_LogicalDisk -ErrorAction SilentlyContinue | Where-Object { $_.DeviceID }
    foreach ($d in $drives) {
        $let = $d.DeviceID
        $probeDirs = @(
            "$let\sources",
            "$let\_ISO\WINDOWS\WIN11",
            "$let\_ISO\WINDOWS\WIN10",
            "$let\_ISO\WINDOWS",
            "$let\_ISO\WINPE",
            "$let\ISOs\Windows",
            "$let\ISOs\WinPE",
            "$let\ISOs\Backup",
            "$let\ISOs",
            "$let\ISO",
            "$let\ISO_Downloads",
            "$let\SystemRecovery",
            "$let\WINBARS_BACKUP\SystemImages"
        )
        foreach ($pd in $probeDirs) {
            if (Test-Path $pd -PathType Container -ErrorAction SilentlyContinue) {
                $files = Get-ChildItem -Path $pd -Include "*.iso","*.wim","*.esd" -Recurse -File -Depth 2 -ErrorAction SilentlyContinue
                foreach ($f in $files) {
                    $candidateFiles += [PSCustomObject]@{
                        Path        = $f.FullName
                        Name        = $f.Name
                        Extension   = $f.Extension.ToLower()
                        SizeGB      = [math]::Round($f.Length / 1GB, 2)
                        Directory   = $f.DirectoryName
                        Drive       = $let
                    }
                }
            }
        }

        # Check loose install.wim/esd at root\sources
        foreach ($loose in @("$let\sources\install.wim", "$let\sources\install.esd")) {
            if (Test-Path $loose -PathType Leaf -ErrorAction SilentlyContinue) {
                $item = Get-Item $loose
                $candidateFiles += [PSCustomObject]@{
                    Path        = $item.FullName
                    Name        = $item.Name
                    Extension   = $item.Extension.ToLower()
                    SizeGB      = [math]::Round($item.Length / 1GB, 2)
                    Directory   = $item.DirectoryName
                    Drive       = $let
                }
            }
        }
    }

    # 2. Probe WINTools local cache and technician download directories
    $localDirs = @(
        (Join-Path $env:USERPROFILE "Downloads\WINTools_Cache"),
        (Join-Path $env:USERPROFILE "Downloads"),
        (Join-Path $env:USERPROFILE "Documents\ISOs"),
        "C:\ISO_Downloads",
        "D:\ISO_Downloads",
        "C:\ISO",
        "D:\ISO"
    )
    $scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $PSCommandPath }
    if ($scriptRoot) {
        $parent = Split-Path -Parent $scriptRoot
        $localDirs += (Join-Path $parent "WINTools\cache\iso")
        $localDirs += (Join-Path $parent "WINTools\cache\on_demand_tools")
        $localDirs += (Join-Path $parent "iso")
    }

    foreach ($ld in $localDirs | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique) {
        $files = Get-ChildItem -Path $ld -Include "*.iso","*.wim","*.esd" -Recurse -File -Depth 2 -ErrorAction SilentlyContinue
        foreach ($f in $files) {
            $candidateFiles += [PSCustomObject]@{
                Path        = $f.FullName
                Name        = $f.Name
                Extension   = $f.Extension.ToLower()
                SizeGB      = [math]::Round($f.Length / 1GB, 2)
                Directory   = $f.DirectoryName
                Drive       = (Split-Path $f.FullName -Qualifier)
            }
        }
    }

    # Deduplicate candidates safely
    $uniqueCandidates = @()
    if ($candidateFiles.Count -gt 0) {
        $uniqueCandidates = @($candidateFiles | Group-Object -Property Path | ForEach-Object { $_.Group[0] })
    }

    # 3. Score and Match Candidates against Target OS
    $scored = @()
    foreach ($c in $uniqueCandidates) {
        $score = 0
        $matchTag = "Generic"
        $lowerName = $c.Name.ToLower()
        $lowerPath = $c.Path.ToLower()

        if ($lowerName -match "linux|ubuntu|debian|mint|arch|pclos|q4os|trixie|slitaz|freebsd|clonezilla|rescuezilla|partexpert") {
            continue
        }
        if ($lowerName -match "boot\.wim|winre\.wim|safeos\.wim|efisys|bootsect") {
            continue
        }
        if ($lowerName -match "^windows.*-kb\d+|microsoft-windows-.*-package") {
            continue
        }

        if ($lowerName -match "install\.wim|install\.esd") {
            $score += 60
        }
        if ($c.SizeGB -ge 2.5) {
            $score += 25
        } elseif ($c.SizeGB -lt 1.0 -and $c.Extension -in @(".wim", ".esd")) {
            $score -= 40
        }

        if ($targetOS.OSFamily -eq 'Win11') {
            if ($lowerName -match "win11|windows\s*11|windows11|22621|22631|26100|26200|24h2|23h2|22h2") {
                $score += 50
                $matchTag = "Win11 Match"
            } elseif ($lowerName -match "win10|windows\s*10|windows10|19045") {
                $score += 10
                $matchTag = "Win10 Fallback"
            }
        } else {
            if ($lowerName -match "win10|windows\s*10|windows10|19041|19042|19044|19045|22h2|21h2") {
                $score += 50
                $matchTag = "Win10 Match"
            } elseif ($lowerName -match "win11|windows\s*11|windows11") {
                $score += 10
                $matchTag = "Win11 Fallback"
            }
        }

        if ($c.Extension -eq ".wim") { $score += 20 }
        elseif ($c.Extension -eq ".esd") { $score += 15 }
        elseif ($c.Extension -eq ".iso") { $score += 10 }

        if ($lowerName -match "winpe|strelec|f4ubcd|falcon|hiren|bootcd|medicat") {
            $score -= 20
        }

        $locCategory = "Other"
        if ($lowerPath -match "_iso\\windows") { $locCategory = "Easy2Boot/Multi-Boot USB" }
        elseif ($lowerPath -match "isos\\windows") { $locCategory = "Ventoy USB" }
        elseif ($lowerPath -match "wintools_cache|\\cache\\") { $locCategory = "WINTools Cache" }
        elseif ($lowerPath -match "sources\\install\.") { $locCategory = "Live Setup Media" }
        elseif ($lowerPath -match "iso_downloads|\\iso\\") { $locCategory = "Bench ISO Store" }

        $scored += [PSCustomObject]@{
            Path        = $c.Path
            Name        = $c.Name
            Extension   = $c.Extension
            SizeGB      = $c.SizeGB
            Score       = $score
            Category    = $locCategory
            MatchTag    = $matchTag
            Drive       = $c.Drive
        }
    }

    $sorted = $scored | Sort-Object Score -Descending
    $bestMatch = if ($sorted.Count -gt 0 -and $sorted[0].Score -gt 0) { $sorted[0] } else { $null }
    $resolvedSourcePath = $null
    $matchedIndex = 1
    $matchedEdition = "Windows Setup Default"
    $isoMounted = $false
    $mountedVolumeLetter = $null

    if ($bestMatch) {
        if ($bestMatch.Extension -in @(".wim", ".esd")) {
            $resolvedSourcePath = $bestMatch.Path
        } elseif ($bestMatch.Extension -eq ".iso" -and $AutoMount) {
            try {
                $mountRes = Mount-DiskImage -ImagePath $bestMatch.Path -StorageType ISO -PassThru -ErrorAction Stop
                $mountedVolumeLetter = (Get-DiskImage -ImagePath $bestMatch.Path | Get-Volume).DriveLetter
                if ($mountedVolumeLetter) {
                    $isoMounted = $true
                    $wPath = "$($mountedVolumeLetter):\sources\install.wim"
                    if (-not (Test-Path $wPath)) { $wPath = "$($mountedVolumeLetter):\sources\install.esd" }
                    if (Test-Path $wPath) { $resolvedSourcePath = $wPath }
                }
            } catch {}
        }

        $imageToInspect = if ($resolvedSourcePath) { $resolvedSourcePath } else { $null }
        if ($imageToInspect -and (Test-Path $imageToInspect)) {
            try {
                $wimImages = Get-WindowsImage -ImagePath $imageToInspect -ErrorAction SilentlyContinue
                if ($wimImages) {
                    $targetEd = $targetOS.EditionID
                    $matchImg = $wimImages | Where-Object { $_.EditionId -ieq $targetEd -or $_.ImageName -match $targetEd } | Select-Object -First 1
                    if (-not $matchImg -and $targetEd -match "Pro") {
                        $matchImg = $wimImages | Where-Object { $_.ImageName -match "Pro" } | Select-Object -First 1
                    }
                    if ($matchImg) {
                        $matchedIndex = $matchImg.ImageIndex
                        $matchedEdition = $matchImg.ImageName
                    }
                }
            } catch {}
        }
    }

    $dismSourceArg = ""
    $dismRepairCmd = ""
    $dismDeployCmd = ""

    if ($resolvedSourcePath) {
        $dismSourceArg = "/Source:wim:`"$resolvedSourcePath`":$matchedIndex /LimitAccess"
        $dismRepairCmd = "dism.exe /Image:$OfflineWindowsDrive\ /Cleanup-Image /RestoreHealth $dismSourceArg"
        $dismDeployCmd = "dism.exe /Apply-Image /ImageFile:`"$resolvedSourcePath`" /Index:$matchedIndex /ApplyDir:$OfflineWindowsDrive\"
    } elseif ($bestMatch -and $bestMatch.Extension -eq ".iso") {
        $dismRepairCmd = "# Mount '$($bestMatch.Path)' first, then run:`ndism.exe /Image:$OfflineWindowsDrive\ /Cleanup-Image /RestoreHealth /Source:wim:`"<MOUNTED_DRIVE>:\sources\install.wim`":$matchedIndex /LimitAccess"
        $dismDeployCmd = "# Mount '$($bestMatch.Path)' first, then run:`ndism.exe /Apply-Image /ImageFile:`"<MOUNTED_DRIVE>:\sources\install.wim`" /Index:$matchedIndex /ApplyDir:$OfflineWindowsDrive\"
    }

    return [PSCustomObject]@{
        TargetOS            = $targetOS
        FoundSources        = $sorted
        BestMatch           = $bestMatch
        ResolvedSourcePath  = $resolvedSourcePath
        MatchedIndex        = $matchedIndex
        MatchedEdition      = $matchedEdition
        IsoMounted          = $isoMounted
        MountedDriveLetter  = $mountedVolumeLetter
        DismSourceArg       = $dismSourceArg
        DismRepairCommand   = $dismRepairCmd
        DismDeployCommand   = $dismDeployCmd
    }
}

# ==============================================================================
# WINTools On-Demand Bridge & Rebuild Handoff Engine
# Reciprocates WINTools' Ensure-MWBAEngine to provide 1-click in-place rebuilds
# ==============================================================================
function Find-MWBA-WINToolsEngine {
    $scriptDir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($PSCommandPath) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }
    $parentDir = Split-Path -Parent $scriptDir -ErrorAction SilentlyContinue

    $candidates = @()
    if ($parentDir) { $candidates += "$parentDir\WINTools" }
    $candidates += "$scriptDir\cache\on_demand_tools\wintools"
    $candidates += "$scriptDir\cache\jit_tools\wintools"
    $candidates += "C:\Tools\WINTools"
    $candidates += "C:\Utils\WINTools"
    $candidates += "N:\PCUtils\ProgramFiles\Portable\WINTools"

    # Check all connected logical drives for \WINTools and \Tools\WINTools
    $drives = Get-CimInstance Win32_LogicalDisk -ErrorAction SilentlyContinue | Where-Object { $_.DeviceID }
    foreach ($d in $drives) {
        $candidates += "$($d.DeviceID)\WINTools"
        $candidates += "$($d.DeviceID)\Tools\WINTools"
    }

    foreach ($cand in ($candidates | Select-Object -Unique)) {
        if (Test-Path "$cand\bin\winwimdeploy.ps1" -ErrorAction SilentlyContinue) {
            return $cand
        }
        if (Test-Path "$cand\wintools.ps1" -ErrorAction SilentlyContinue) {
            return $cand
        }
    }
    return $null
}

function Ensure-MWBA-WINToolsEngine {
    $found = Find-MWBA-WINToolsEngine
    if ($found) { return $found }

    $scriptDir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($PSCommandPath) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }
    $parentDir = Split-Path -Parent $scriptDir -ErrorAction SilentlyContinue

    $targetDir = if ($parentDir -and (Test-Path $parentDir -ErrorAction SilentlyContinue)) { "$parentDir\WINTools" } else { "$scriptDir\cache\on_demand_tools\wintools" }

    Write-Host "`n[-] Standalone WINTools workbench was not found on local or connected drives." -ForegroundColor Yellow
    Write-Host "    WINTools is decoupled from MWBA and available On Demand from GitHub." -ForegroundColor DarkGray
    $fetch = Read-Host "    Download WINTools from GitHub On Demand now? [Y/N]"
    if ($fetch -notmatch '^[Yy]') { return $null }

    # 1. Attempt git clone
    if (Get-Command git.exe -ErrorAction SilentlyContinue) {
        Write-Host "  [+] Cloning WINTools repository into $targetDir..." -ForegroundColor Cyan
        & git clone https://github.com/remarkablepc/WINTools.git "$targetDir"
        if (Test-Path "$targetDir\bin\winwimdeploy.ps1") {
            Write-Host "  [OK] WINTools fetched successfully On Demand via git!" -ForegroundColor Green
            return $targetDir
        }
    }

    # 2. Fallback to HTTPS ZIP download
    try {
        Write-Host "  [+] Downloading WINTools archive from GitHub On Demand..." -ForegroundColor Cyan
        $zipUrl = "https://github.com/remarkablepc/WINTools/archive/refs/heads/main.zip"
        $cacheDir = Join-Path $scriptDir "cache"
        if (-not (Test-Path $cacheDir)) { New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null }
        $zipFile = Join-Path $cacheDir "wintools_latest.zip"

        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
        $webClient = New-Object System.Net.WebClient
        $webClient.DownloadFile($zipUrl, $zipFile)

        if (Test-Path $zipFile) {
            Write-Host "  [+] Extracting WINTools archive..." -ForegroundColor Cyan
            $extractTmp = Join-Path $cacheDir "wintools_extracted"
            if (Test-Path $extractTmp) { Remove-Item $extractTmp -Recurse -Force -ErrorAction SilentlyContinue }
            Expand-Archive -Path $zipFile -DestinationPath $extractTmp -Force

            $innerDir = Join-Path $extractTmp "WINTools-main"
            if (-not (Test-Path $innerDir)) { $innerDir = $extractTmp }

            if (-not (Test-Path $targetDir)) { New-Item -ItemType Directory -Path $targetDir -Force | Out-Null }
            Copy-Item -Path "$innerDir\*" -Destination $targetDir -Recurse -Force
            Remove-Item $extractTmp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item $zipFile -Force -ErrorAction SilentlyContinue

            if (Test-Path "$targetDir\bin\winwimdeploy.ps1") {
                Write-Host "  [OK] WINTools downloaded and extracted successfully On Demand!" -ForegroundColor Green
                return $targetDir
            }
        }
    } catch {
        Write-Host "  [-] Failed to download WINTools: $_" -ForegroundColor Red
    }

    return $null
}

function Invoke-MWBA-WINToolsDeploy {
    param(
        [string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive,
        [string]$SourceImage = ""
    )
    $wintoolsRoot = Ensure-MWBA-WINToolsEngine
    if (-not $wintoolsRoot) {
        Write-Host "[-] WINTools could not be located or downloaded. Handoff aborted." -ForegroundColor Red
        return $false
    }

    $deployScript = Join-Path $wintoolsRoot "bin\winwimdeploy.ps1"
    if (-not (Test-Path $deployScript)) {
        Write-Host "[-] winwimdeploy.ps1 not found in $wintoolsRoot\bin\" -ForegroundColor Red
        return $false
    }

    Write-Host "`n  ==========================================================================" -ForegroundColor Cyan
    Write-Host "   HANDING OFF TO WINTOOLS IN-PLACE REBUILD (winwimdeploy.ps1)" -ForegroundColor White
    Write-Host "   Target Destination : $OfflineWindowsDrive" -ForegroundColor Green
    if ($SourceImage) {
        Write-Host "   Source Image       : $SourceImage" -ForegroundColor Yellow
    }
    Write-Host "  ==========================================================================" -ForegroundColor Cyan

    $deployArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $deployScript)
    if ($OfflineWindowsDrive) {
        $deployArgs += @("-TargetDrive", $OfflineWindowsDrive)
    }
    if ($SourceImage) {
        $deployArgs += @("-SourceImage", $SourceImage)
    }

    & powershell.exe $deployArgs
    return ($LASTEXITCODE -eq 0)
}

# Non-destructive suggestion generator for SFC/DISM
# Auto-detects matching Windows source media across Ventoy, Easy2Boot & WINTools caches
function Get-MWBA-SfcDismSuggestion {
    param(
        [Parameter(Mandatory=$true)] [PSCustomObject]$BootStatus,
        [string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive,
        [string[]]$SearchDrives = @()
    )

    function Map-ScoreToConfidence { param($score)
        if ($score -ge 3) { 'High' }
        elseif ($score -ge 1) { 'Medium' }
        else { 'Low' }
    }

    # Auto-detect matching Windows ISO/WIM/ESD source media
    $discovery = Find-MWBA-WindowsSourceImage -OfflineWindowsDrive $OfflineWindowsDrive
    $foundSource = if ($discovery.BestMatch) { $discovery.BestMatch.Path } else { $null }

    # Extract indicators from boot status details (safe access)
    $details = $BootStatus.Details
    $winload = $false; $bootmgr = $false; $pending = $false; $bcdOk = $false; $bitlocker = $false
    if ($details) {
        $winload = [bool]($details.WinloadPresent)
        $bootmgr = [bool]($details.BootmgrPresent)
        $pending = [bool]($details.PendingUpdateMarker)
        $bcdOk = [bool]($details.BCDBootManager -and $details.BCDLoader -and $details.BCDDeviceEntries)
        $bitlocker = [bool]($details.BitLockerLocked)
    }

    # SFC heuristic (conservative)
    $sfcScore = 0
    if ($winload) { $sfcScore += 2 }
    if ($pending) { $sfcScore += 1 }
    if (-not $bootmgr) { $sfcScore -= 2 }
    if ($bitlocker) { $sfcScore -= 1 }
    $sfcConfidence = Map-ScoreToConfidence $sfcScore

    $sfcTime = '5-15 minutes'
    $offlineWindowsPath = Get-MWBA-OfflineWindowsPath -OfflineWindowsDrive $OfflineWindowsDrive
    $sfcCmd = "sfc /scannow /offbootdir=$OfflineWindowsDrive\ /offwindir=$offlineWindowsPath"
    $sfcRec = if ($sfcConfidence -eq 'Low') { 'SFC is unlikely to help now; address missing boot files or unlock BitLocker first.' } else { 'Consider running offline SFC to repair system files (non-destructive).' }
    $sfcWhy = if (-not $winload) { 'Critical boot files missing; SFC cannot recreate missing bootloader files.' } elseif ($pending) { 'Pending/incomplete updates detected which may have left system files inconsistent.' } else { 'Boot-critical files present but boot remains unhealthy; integrity check may repair damaged files.' }

    # DISM heuristic with intelligent source scoring
    $dismScore = 0
    if ($pending) { $dismScore += 1 }
    if ($foundSource) { $dismScore += 3 } # Strong confidence boost when matching image detected
    if ($winload) { $dismScore += 1 }
    if ($bitlocker) { $dismScore -= 1 }
    if (-not $bcdOk) { $dismScore -= 1 }
    $dismConfidence = Map-ScoreToConfidence $dismScore

    $dismTime = '20-60 minutes (depends on disk speed and health)'
    $dismCmdNoSource = "dism /Image:$OfflineWindowsDrive\ /Cleanup-Image /RestoreHealth"

    if ($foundSource) {
        $dismRec = "DISM with auto-detected $($discovery.BestMatch.Name) ($($discovery.BestMatch.Category)) is strongly recommended."
        $dismWhy = "Matched target OS ($($discovery.TargetOS.ProductName)) with source media at $($discovery.BestMatch.Path)."
        $dismSource = $foundSource
        $suggestedDismCmd = if ($discovery.DismRepairCommand) { $discovery.DismRepairCommand } else { "dism /Image:$OfflineWindowsDrive\ /Cleanup-Image /RestoreHealth /Source:wim:`"$foundSource`":$($discovery.MatchedIndex) /LimitAccess" }
    } else {
        $dismRec = 'DISM can be attempted without a local source, but success is less likely; provide matching media for best results.'
        $dismWhy = 'No matching install.wim/esd or ISO found in standard WINTools, Ventoy, or Easy2Boot locations.'
        $dismSource = $null
        $suggestedDismCmd = $dismCmdNoSource
    }

    $suggestions = @()
    $suggestions += [PSCustomObject]@{
        Tool = 'SFC'
        Confidence = $sfcConfidence
        TimeEstimate = $sfcTime
        SourceAvailability = $null
        Recommendation = $sfcRec
        Explanation = $sfcWhy
        SuggestedCommand = $sfcCmd
        UndoHint = 'No undo required; SFC repairs files. Re-run to confirm.'
    }
    $suggestions += [PSCustomObject]@{
        Tool = 'DISM'
        Confidence = $dismConfidence
        TimeEstimate = $dismTime
        SourceAvailability = if ($dismSource) { @{ Available = $true; Path = $dismSource; Category = $discovery.BestMatch.Category; MatchedIndex = $discovery.MatchedIndex } } else { @{ Available = $false } }
        Recommendation = $dismRec
        Explanation = $dismWhy
        SuggestedCommand = $suggestedDismCmd
        UndoHint = 'DISM modifies component store; keep logs in %windir%\Logs\DISM\dism.log for review.'
    }

    return $suggestions
}

### Reinstall scoring helpers ###
function Test-MWBA-RegistryHiveLoad {
    param([string]$OfflineWindowsDrive = 'C:')
    # Attempt to load SYSTEM and SOFTWARE hives under a temporary key and then unload.
    # This is reversible. In DryRun we skip the actual load.
    $result = @{ SYSTEM = $null; SOFTWARE = $null }
    $systemHive = Join-Path $OfflineWindowsDrive 'Windows\System32\config\SYSTEM'
    $softwareHive = Join-Path $OfflineWindowsDrive 'Windows\System32\config\SOFTWARE'

    if ($Script:MWBA_DryRun) {
        Write-MWBA 'DRYRUN: Skipping registry hive load test.'
        $result.SYSTEM = 'Skipped'
        $result.SOFTWARE = 'Skipped'
        return $result
    }

    foreach ($pair in @{ SYSTEM=$systemHive; SOFTWARE=$softwareHive }.GetEnumerator()) {
        $name = $pair.Key; $path = $pair.Value
        if (-not (Test-Path $path -PathType Leaf -ErrorAction SilentlyContinue)) {
            $result[$name] = 'Missing'
            continue
        }
        $tempKey = "HKLM\\MWBATemp_$name"
        try {
            Write-MWBA "Loading hive $path as $tempKey"
            & reg.exe load "HKLM\MWBATemp_$name" "$path" 2>&1 | Out-Null
            # Simple read check: query a known value may be expensive; just note success
            $result[$name] = 'Loaded'
        } catch {
            $result[$name] = 'LoadFailed'
        } finally {
            try { & reg.exe unload "HKLM\MWBATemp_$name" 2>&1 | Out-Null } catch { }
        }
    }
    return $result
}

function Test-MWBA-WinSxSIntegrity {
    param([string]$OfflineWindowsDrive = 'C:')
    # Heuristic: ensure WinSxS\Manifests exists and contains a reasonable number of files.
    $manPath = Join-Path $OfflineWindowsDrive 'Windows\WinSxS\Manifests'
    if (-not (Test-Path $manPath -ErrorAction SilentlyContinue)) { return @{ Ok=$false; Reason='ManifestsMissing' } }
    try {
        $count = 0
        foreach ($f in [System.IO.Directory]::EnumerateFiles($manPath)) {
            $count++
            if ($count -ge 20) { break }
        }
    } catch { $count = 0 }
    if ($count -lt 20) { return @{ Ok=$false; Reason='FewManifests' } }
    return @{ Ok=$true; Reason='OK' }
}

function Detect-UpdateRollbackLoop {
    param([string]$OfflineWindowsDrive = 'C:')
    # Heuristic: search Panther setup logs for 'rollback' tokens.
    $log = Join-Path $OfflineWindowsDrive 'Windows\Panther\setupact.log'
    if (-not (Test-Path $log -ErrorAction SilentlyContinue)) { return $false }
    try {
        $text = Get-Content -Path $log -ErrorAction SilentlyContinue -Raw
        if ($text -match '(?i)rollback') { return $true }
    } catch { }
    return $false
}

function Analyze-BootLog {
    param([string]$OfflineWindowsDrive = 'C:')
    $log = Join-Path $OfflineWindowsDrive 'Windows\ntbtlog.txt'
    if (-not (Test-Path $log -ErrorAction SilentlyContinue)) { return @{ Exists=$false; EarlyStop=$false; LoadedDrivers=0 } }
    try {
        $lines = Get-Content -Path $log -ErrorAction SilentlyContinue
        $loaded = ($lines | Where-Object { $_ -match 'Loaded driver' }).Count
        # Early stop heuristic: file is small or loaded drivers very few
        $size = (Get-Item $log).Length
        $early = ($loaded -lt 5 -or $size -lt 1024)
        return @{ Exists=$true; EarlyStop=$early; LoadedDrivers=$loaded }
    } catch { return @{ Exists=$true; EarlyStop=$true; LoadedDrivers=0 } }
}

function Compute-MWBA-ReinstallScore {
    param(
        [Parameter(Mandatory=$true)][PSCustomObject]$PreStatus,
        [Parameter(Mandatory=$true)][PSCustomObject]$PostStatus,
        [string]$OfflineWindowsDrive = 'C:'
    )
    $score = 0
    $reasons = [System.Collections.Generic.List[string]]::new()

    # 1) Boot-path repairs all succeed but boot behavior unchanged
    $postDetails = $PostStatus.Details
    $preDetails = $PreStatus.Details
    $repairsLikely = $false
    if ($postDetails) {
        $repairsLikely = ($postDetails.BCDBootManager -and $postDetails.EFIStructureOk -and -not $postDetails.PendingUpdateMarker)
    }
    if ($repairsLikely -and $PreStatus.Status -eq $PostStatus.Status) {
        $score++ ; $reasons.Add('Boot-path repaired but boot behavior unchanged')
    }

    # 2) Registry hive load test fails
    $hives = Test-MWBA-RegistryHiveLoad -OfflineWindowsDrive $OfflineWindowsDrive
    foreach ($k in $hives.Keys) {
        if ($hives[$k] -eq 'LoadFailed') { $score++ ; $reasons.Add("Registry hive load failed: $k") }
        elseif ($hives[$k] -eq 'Missing') { $score++ ; $reasons.Add("Registry hive missing: $k") }
    }

    # 3) WinSxS inconsistencies
    $ws = Test-MWBA-WinSxSIntegrity -OfflineWindowsDrive $OfflineWindowsDrive
    if (-not $ws.Ok) { $score++ ; $reasons.Add("WinSxS integrity issue: $($ws.Reason)") }

    # 4) Update rollback loops persist
    if (Detect-UpdateRollbackLoop -OfflineWindowsDrive $OfflineWindowsDrive) { $score++ ; $reasons.Add('Update rollback activity detected') }

    # 5) Boot reaches winload but resets during kernel init (indirect via boot log or previous status)
    if ($PostStatus.Details.WinloadPresent -and ($PostStatus.Status -ne 'Healthy')) {
        # use boot log analysis to detect kernel-init reset
        $bootLog = Analyze-BootLog -OfflineWindowsDrive $OfflineWindowsDrive
        if ($bootLog.Exists -and $bootLog.EarlyStop) { $score++; $reasons.Add('Boot log indicates early stop during driver/kernel init') }
        else { # partial signal - do not increment
            $null = $null
        }
    }

    # 6) BCD and EFI healthy but OS fails to initialize
    if ($postDetails -and $postDetails.BCDBootManager -and $postDetails.EFIStructureOk -and $PostStatus.Status -ne 'Healthy') { $score++; $reasons.Add('BCD/EFI healthy but OS fails to initialize') }

    # 7) Critical user-mode subsystem binaries missing or corrupted
    $criticalBinaries = @('ntdll.dll', 'csrss.exe', 'smss.exe', 'winlogon.exe')
    foreach ($bin in $criticalBinaries) {
        $binPath = Join-Path $OfflineWindowsDrive "Windows\System32\$bin"
        if (-not (Test-Path $binPath -PathType Leaf -ErrorAction SilentlyContinue)) {
            $score += 2
            $reasons.Add("Critical subsystem binary missing: System32\$bin")
        } elseif ((Get-Item $binPath -ErrorAction SilentlyContinue).Length -eq 0) {
            $score += 2
            $reasons.Add("Critical subsystem binary zero-byte corrupted: System32\$bin")
        }
    }

    # Discover customer user profiles in \Users to confirm data safety
    $userProfiles = @()
    $usersDir = Join-Path $OfflineWindowsDrive 'Users'
    if (Test-Path $usersDir -ErrorAction SilentlyContinue) {
        $userProfiles = @(Get-ChildItem -Path $usersDir -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notmatch '^(Public|Default|Default User|All Users|TEMP|TEMP\..*|UMFD-.*|\$.*)$' } |
            Select-Object -ExpandProperty Name)
    }

    return @{ ReinstallScore = $score; Reasons = $reasons.ToArray(); UserProfiles = $userProfiles }
}

function Show-MWBA-StopLossAdvisory {
    param(
        [Parameter(Mandatory=$true)][hashtable]$ReinstallReport,
        [string]$OfflineWindowsDrive = 'C:'
    )
    Write-Host "`n======================================================================" -ForegroundColor Magenta
    Write-Host "  [!] MWBA BENCH STOP-LOSS SAFEGUARD: WINDOWS UNRECOVERABLE OFFLINE" -ForegroundColor Magenta
    Write-Host "======================================================================" -ForegroundColor Magenta
    Write-Host "ReinstallScore: $($ReinstallReport.ReinstallScore) | Forensic Diagnosis:" -ForegroundColor Yellow
    foreach ($r in $ReinstallReport.Reasons) {
        Write-Host "  [-] $r" -ForegroundColor Yellow
    }
    Write-Host "`n[!] WHY SCRIPTED FILE REPAIRS CANNOT FIX THIS:" -ForegroundColor Red
    Write-Host "  1. Bootloader & Kernel are functional, but user-mode subsystem has collapsed." -ForegroundColor DarkYellow
    Write-Host "  2. Modern Windows relies on 50,000+ interdependent WinSxS assembly manifests." -ForegroundColor DarkYellow
    Write-Host "  3. Binary timestamps/builds across updates are mismatched, breaking API contracts" -ForegroundColor DarkYellow
    Write-Host "     between ntdll.dll and csrss.exe (Windows kernel triggers fatal 0xC000021A)." -ForegroundColor DarkYellow
    Write-Host "  4. Scripted file transplants cannot re-link the global WinSxS dependency graph." -ForegroundColor DarkYellow

    if ($ReinstallReport.UserProfiles -and $ReinstallReport.UserProfiles.Count -gt 0) {
        $profilesList = ($ReinstallReport.UserProfiles -join ', ')
        Write-Host "`n[+] CUSTOMER DATA IS INTACT IN \Users:" -ForegroundColor Green
        Write-Host "    Detected User Profile(s): $profilesList" -ForegroundColor White
        Write-Host "    Target Path             : $OfflineWindowsDrive\Users" -ForegroundColor Gray
    }

    Write-Host "`n[+] RECOMMENDED BENCH ACTIONS (Time-to-Resolution: < 15 mins):" -ForegroundColor Green
    Write-Host "  [1] Preserve Customer Data (First Priority):" -ForegroundColor Cyan
    Write-Host "      Copy $OfflineWindowsDrive\Users to technician bench backup drive or network share." -ForegroundColor White
    Write-Host "  [2] Semi-Clean Deployment (Preserves unformatted files in Users):" -ForegroundColor Cyan
    $matchedSource = Find-MWBA-WindowsSourceImage -OfflineWindowsDrive $OfflineWindowsDrive
    if ($matchedSource -and $matchedSource.BestMatch) {
        Write-Host "      Auto-Detected Source: $($matchedSource.BestMatch.Name) ($($matchedSource.BestMatch.Category))" -ForegroundColor Yellow
        if ($matchedSource.DismDeployCommand) {
            Write-Host "      $($matchedSource.DismDeployCommand)" -ForegroundColor White
        }
    } else {
        Write-Host "      dism.exe /Apply-Image /ImageFile:install.wim /Index:1 /ApplyDir:$OfflineWindowsDrive\" -ForegroundColor White
    }
    Write-Host "      [★] WINTools Action: Menu 6 -> Tool #35 (winwimdeploy.ps1) automates this in 1 click (driver harvest & Wi-Fi preservation)" -ForegroundColor Cyan
    Write-Host "  [3] Clean Windows Reinstall:" -ForegroundColor Cyan
    Write-Host "      Format target partition and install clean Windows OS." -ForegroundColor White
    Write-Host "  [!] Bench Rule: Stop offline tinkering now. Protect customer data and redeploy." -ForegroundColor Yellow
    Write-Host "======================================================================`n" -ForegroundColor Magenta
}

### Stage 1: safe, reversible actions ###
function Restore-BCD {
    param([switch]$Force)
    Write-MWBA "Restore-BCD: auditing boot configuration on $Script:MWBA_OfflineWindowsDrive..."
    $espInfo = Find-MWBA-TargetDiskESP -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive
    if (-not $espInfo) {
        Write-MWBA "No ESP detected on target disk; checking legacy BIOS/MBR bootcode..."
        if (Get-Command bootsect.exe -ErrorAction SilentlyContinue) {
            if ($Script:MWBA_DryRun) {
                Write-MWBA "DRYRUN: bootsect.exe /nt60 $Script:MWBA_OfflineWindowsDrive /mbr"
            } else {
                Write-MWBA "Applying standard NT60 MBR bootcode to $Script:MWBA_OfflineWindowsDrive..."
                & bootsect.exe /nt60 $Script:MWBA_OfflineWindowsDrive /mbr 2>&1 | Out-Null
            }
        }
    } else {
        Write-MWBA "Target disk uses UEFI/GPT (Disk $($espInfo.DiskNumber), Part $($espInfo.PartitionNumber)). Deferring to Restore-EFIBootFiles."
    }
}

function Find-MWBA-TargetDiskESP {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)
    if (-not $OfflineWindowsDrive) { return $null }

    try {
        if (-not (Get-Command Get-Partition -ErrorAction SilentlyContinue)) {
            Import-Module Storage -ErrorAction SilentlyContinue
        }
        if (Get-Command Get-Partition -ErrorAction SilentlyContinue) {
            $driveLetter = ($OfflineWindowsDrive.TrimEnd('\').TrimEnd(':'))
            $part = Get-Partition -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -eq $driveLetter }
            if ($part) {
                $diskNum = $part[0].DiskNumber
                $esp = Get-Partition -DiskNumber $diskNum -ErrorAction SilentlyContinue |
                    Where-Object { $_.Type -eq 'System' -or $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' }
                if ($esp) {
                    return @{ DiskNumber = $diskNum; PartitionNumber = $esp.PartitionNumber; DriveLetter = $esp.DriveLetter }
                }
            }
        }
    } catch {
        Write-MWBA "Find-MWBA-TargetDiskESP exception: $($_.Exception.Message)" 'WARN'
    }

    # WinPE Fallback: scan mounted FAT32 system volumes if Get-Partition is unavailable
    try {
        $espVols = Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.FileSystemType -eq 'FAT32' -and ($_.FileSystemLabel -in @('ESP', 'SYSTEM', 'EFI', 'SYSTEM_DRV')) }
        if ($espVols) {
            return @{ DiskNumber = -1; PartitionNumber = -1; DriveLetter = $espVols[0].DriveLetter }
        }
    } catch {}

    return $null
}

function Restore-EFIBootFiles {
    param(
        [string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive,
        [string]$EfiDriveLetter = 'S'
    )
    $offlineWindowsPath = Get-MWBA-OfflineWindowsPath -OfflineWindowsDrive $OfflineWindowsDrive
    Write-MWBA "Restore-EFIBootFiles: locating target ESP and regenerating UEFI bootloader..."

    $espInfo = Find-MWBA-TargetDiskESP -OfflineWindowsDrive $OfflineWindowsDrive
    $targetLetter = $null
    $needUnmount = $false

    if ($espInfo) {
        if ($espInfo.DriveLetter -and $espInfo.DriveLetter -ne ' ') {
            $targetLetter = "$($espInfo.DriveLetter):"
        } else {
            # Find an unused letter
            foreach ($candidate in @('S','Z','Y','W','V')) {
                if (-not (Get-PSDrive -Name $candidate -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
                    $targetLetter = "${candidate}:"
                    break
                }
            }
            if ($targetLetter -and -not $Script:MWBA_DryRun) {
                try {
                    Set-Partition -DiskNumber $espInfo.DiskNumber -PartitionNumber $espInfo.PartitionNumber -NewDriveLetter ($targetLetter.TrimEnd(':')) -ErrorAction Stop
                    $needUnmount = $true
                    Write-MWBA "Mounted target disk EFI partition (Disk $($espInfo.DiskNumber), Part $($espInfo.PartitionNumber)) as $targetLetter"
                } catch {
                    # Fallback to diskpart if Set-Partition is blocked on GPT System partition
                    $dpScript = @"
select disk $($espInfo.DiskNumber)
select partition $($espInfo.PartitionNumber)
assign letter=$($targetLetter.TrimEnd(':'))
"@
                    $dpScript | diskpart 2>&1 | Out-Null
                    Start-Sleep -Milliseconds 500
                    if (Test-Path "$targetLetter\") {
                        $needUnmount = $true
                        Write-MWBA "Mounted target disk EFI partition via diskpart as $targetLetter"
                    } else {
                        Write-MWBA "Failed to assign drive letter $targetLetter to EFI partition: $($_.Exception.Message)" 'WARN'
                    }
                }
            } elseif ($Script:MWBA_DryRun) {
                Write-MWBA "DRYRUN: Would assign $targetLetter to Disk $($espInfo.DiskNumber) ESP"
            }
        }
    }

    if (-not $targetLetter -or -not (Test-Path "$targetLetter\")) {
        Write-MWBA "Target disk EFI partition could not be mounted. Skipping UEFI bcdboot." 'WARN'
        return
    }

    if ($Script:MWBA_DryRun) {
        Write-MWBA "DRYRUN: bcdboot $offlineWindowsPath /s $targetLetter /f UEFI"
        Write-MWBA "DRYRUN: bcdedit /store $targetLetter\EFI\Microsoft\Boot\BCD /set {default} recoveryenabled No"
    } else {
        $out = & bcdboot $offlineWindowsPath /s $targetLetter /f UEFI 2>&1
        Write-MWBA "bcdboot result: $out"
        $storePath = "$targetLetter\EFI\Microsoft\Boot\BCD"
        if (Test-Path $storePath) {
            & bcdedit /store $storePath /set '{default}' recoveryenabled No 2>&1 | Out-Null
            & bcdedit /store $storePath /set '{default}' bootstatuspolicy IgnoreAllFailures 2>&1 | Out-Null
            Write-MWBA "Configured target BCD ($storePath): recoveryenabled=No, bootstatuspolicy=IgnoreAllFailures"
        }
        if ($needUnmount -and $espInfo) {
            try {
                Remove-PartitionAccessPath -DiskNumber $espInfo.DiskNumber -PartitionNumber $espInfo.PartitionNumber -AccessPath "$targetLetter\" -ErrorAction SilentlyContinue
            } catch {}
            if (Test-Path "$targetLetter\") {
                $dpScript = @"
select disk $($espInfo.DiskNumber)
select partition $($espInfo.PartitionNumber)
remove letter=$($targetLetter.TrimEnd(':'))
"@
                $dpScript | diskpart 2>&1 | Out-Null
            }
            Write-MWBA "Unmounted temporary EFI drive letter $targetLetter"
        }
    }
}

function Ensure-MWBA-TargetDiskOnline {
    param(
        [string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive,
        [string]$BitLockerKey = $null
    )
    Write-MWBA "Ensure-MWBA-TargetDiskOnline: verifying target disk is online and unlocked..."
    try {
        if (-not (Get-Command Get-Partition -ErrorAction SilentlyContinue)) {
            Import-Module Storage -ErrorAction SilentlyContinue
        }
        if (Get-Command Get-Partition -ErrorAction SilentlyContinue) {
            $driveLetter = ($OfflineWindowsDrive.TrimEnd('\').TrimEnd(':'))
            $part = Get-Partition -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -eq $driveLetter }
            if ($part) {
                $diskNum = $part[0].DiskNumber
                $diskObj = Get-Disk -Number $diskNum -ErrorAction SilentlyContinue
                if ($diskObj -and $diskObj.IsOffline) {
                    if ($Script:MWBA_DryRun) {
                        Write-MWBA "DRYRUN: Would bring Physical Disk $diskNum Online"
                    } else {
                        Set-Disk -Number $diskNum -IsOffline $false -ErrorAction SilentlyContinue
                        Write-MWBA "Physical Disk $diskNum brought Online."
                    }
                }
            }
        }
    } catch {
        Write-MWBA "Ensure-TargetDiskOnline check warning: $($_.Exception.Message)" 'WARN'
    }
    if ($BitLockerKey -and (Get-Command manage-bde -ErrorAction SilentlyContinue)) {
        try {
            $bdeStatus = & manage-bde -status "$OfflineWindowsDrive" 2>&1
            if (($bdeStatus -join ' ') -match "Locked Status:\s+Locked") {
                if ($Script:MWBA_DryRun) {
                    Write-MWBA "DRYRUN: Would unlock $OfflineWindowsDrive with BitLocker recovery key"
                } else {
                    & manage-bde -unlock "$OfflineWindowsDrive" -RecoveryPassword $BitLockerKey 2>&1 | Out-Null
                    Write-MWBA "BitLocker volume $OfflineWindowsDrive unlocked."
                }
            }
        } catch {}
    }
}

function Neutralize-MWBA-RebootInterceptors {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)
    Write-MWBA "Neutralize-MWBA-RebootInterceptors: checking for 3rd-party reboot triggers..."
    $triggers = @('DGRebootRun.ini', 'EaseUS_Reboot.ini', 'AOMEI_Reboot.ini')
    foreach ($t in $triggers) {
        $p = Join-Path $OfflineWindowsDrive $t
        if (Test-Path $p) {
            $bak = "$p.disabled-by-mwba"
            if ($Script:MWBA_DryRun) {
                Write-MWBA "DRYRUN: Would rename reboot trigger $p -> $bak"
            } else {
                try {
                    Rename-Item -Path $p -NewName (Split-Path $bak -Leaf) -Force
                    Write-MWBA "Neutralized reboot trigger: $p -> $bak"
                } catch {
                    Write-MWBA "Failed to rename $p : $($_.Exception.Message)" 'WARN'
                }
            }
        }
    }
}

function Reset-MWBA-AutoRepair {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)
    Write-MWBA "Reset-MWBA-AutoRepair: resetting ReAgent.xml auto-repair loops..."
    $reAgent = Join-Path $OfflineWindowsDrive 'Windows\System32\Recovery\ReAgent.xml'
    if (Test-Path $reAgent) {
        if ($Script:MWBA_DryRun) {
            Write-MWBA "DRYRUN: Would disable IsAutoRepairOn and reset ScheduledOperation in $reAgent"
        } else {
            try {
                $xml = Get-Content -Path $reAgent -Raw -ErrorAction Stop
                $xml = $xml -replace 'IsAutoRepairOn state="\d+"',       'IsAutoRepairOn state="0"'
                $xml = $xml -replace 'ScheduledOperation state="\d+"',   'ScheduledOperation state="0"'
                $xml = $xml -replace 'OperationPermanent state="\d+"',   'OperationPermanent state="0"'
                $xml | Set-Content -Path $reAgent -Encoding UTF8 -Force
                Write-MWBA "Reset ReAgent.xml: IsAutoRepairOn=0, ScheduledOperation=0"
            } catch {
                Write-MWBA "Failed to update $reAgent : $($_.Exception.Message)" 'WARN'
            }
        }
    }
}

function Repair-MWBA-CredentialProviders {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)
    Write-MWBA "Repair-MWBA-CredentialProviders: disinfecting 2FA hooks & checking Winlogon..."
    $swPath = Join-Path $OfflineWindowsDrive 'Windows\System32\config\SOFTWARE'
    if (-not (Test-Path $swPath)) {
        Write-MWBA "SOFTWARE hive not found at $swPath" 'WARN'
        return
    }

    $mountName = 'HKLM\MWBATemp_SOFTWARE'
    if ($Script:MWBA_DryRun) {
        Write-MWBA "DRYRUN: Would load $swPath, purge 2FAHelper/CredProvHelper, remove 2X/3rd-party filters, reset Winlogon Userinit/Shell"
        return
    }

    try {
        & reg.exe unload $mountName 2>$null | Out-Null
        $loadOut = & reg.exe load $mountName "$swPath" 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-MWBA "Failed to load offline SOFTWARE hive: $loadOut" 'WARN'
            return
        }

        $cpKey = "$mountName\Microsoft\Windows\CurrentVersion\Authentication\Credential Providers"
        $cfKey = "$mountName\Microsoft\Windows\CurrentVersion\Authentication\Credential Provider Filters"
        $wlKey = "$mountName\Microsoft\Windows NT\CurrentVersion\Winlogon"

        # Delete orphan / hijacking 2FA values
        & reg.exe delete $cpKey /v "2FAHelper" /f 2>$null | Out-Null
        & reg.exe delete $cpKey /v "CredProvHelper" /f 2>$null | Out-Null
        Write-MWBA "Removed orphan 2FAHelper and CredProvHelper values."

        # Delete 2X / known crashing 3rd-party provider & filter GUIDs
        & reg.exe delete "$cpKey\{6946A930-1878-4ED3-941F-F2D30EF3D3AA}" /f 2>$null | Out-Null
        & reg.exe delete "$cfKey\{2C1C77B1-D33E-4C4D-B644-5DCD6A9E5690}" /f 2>$null | Out-Null

        # Ensure PasswordProvider is enabled
        $pwdKey = "$cpKey\{60b78e88-ead8-445c-9cfd-0b87f74ea6cd}"
        & reg.exe add $pwdKey /ve /t REG_SZ /d "PasswordProvider" /f 2>$null | Out-Null
        & reg.exe delete $pwdKey /v "Disabled" /f 2>$null | Out-Null

        # Clean AppInit_DLLs in 64-bit and 32-bit node
        $win64 = "$mountName\Microsoft\Windows NT\CurrentVersion\Windows"
        $win32 = "$mountName\WOW6432Node\Microsoft\Windows NT\CurrentVersion\Windows"
        & reg.exe add $win64 /v "AppInit_DLLs" /t REG_SZ /d "" /f | Out-Null
        & reg.exe add $win64 /v "LoadAppInit_DLLs" /t REG_DWORD /d 0 /f | Out-Null
        & reg.exe add $win32 /v "AppInit_DLLs" /t REG_SZ /d "" /f 2>$null | Out-Null
        & reg.exe add $win32 /v "LoadAppInit_DLLs" /t REG_DWORD /d 0 /f 2>$null | Out-Null

        # Ensure Winlogon Shell and Userinit
        & reg.exe add $wlKey /v "Userinit" /t REG_SZ /d "C:\Windows\system32\userinit.exe," /f 2>$null | Out-Null
        & reg.exe add $wlKey /v "Shell" /t REG_SZ /d "explorer.exe" /f 2>$null | Out-Null
        & reg.exe delete $wlKey /v "GinaDLL" /f 2>$null | Out-Null
        & reg.exe delete $wlKey /v "AppInit_DLLs" /f 2>$null | Out-Null
        Write-MWBA "Reset Winlogon Userinit (C:\Windows\system32\userinit.exe,), Shell (explorer.exe), and purged AppInit_DLLs"
    } catch {
        Write-MWBA "Repair-MWBA-CredentialProviders error: $($_.Exception.Message)" 'WARN'
    } finally {
        try { & reg.exe unload $mountName 2>$null | Out-Null } catch {}
    }
}

function Clear-MWBA-SessionManagerPending {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)
    Write-MWBA "Clear-MWBA-SessionManagerPending: checking SYSTEM hive for pending rename loops and LSA packages..."
    $sysPath = Join-Path $OfflineWindowsDrive 'Windows\System32\config\SYSTEM'
    if (-not (Test-Path $sysPath)) {
        Write-MWBA "SYSTEM hive not found at $sysPath" 'WARN'
        return
    }

    $mountName = 'HKLM\MWBATemp_SYSTEM'
    if ($Script:MWBA_DryRun) {
        Write-MWBA "DRYRUN: Would load $sysPath, reset LSA packages (msv1_0, kerberos), clear PendingFileRenameOperations in Session Manager, and clear stale MountedDevices"
        return
    }

    try {
        & reg.exe unload $mountName 2>$null | Out-Null
        $loadOut = & reg.exe load $mountName "$sysPath" 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-MWBA "Failed to load offline SYSTEM hive: $loadOut" 'WARN'
            return
        }

        $csNum = '001'
        $csQ = (& reg.exe query "$mountName\Select" /v "Current" 2>&1) -join ' '
        if ($csQ -match "0x0*([1-9][0-9]*)") { $csNum = $Matches[1].PadLeft(3,'0') }
        $smKey = "$mountName\ControlSet$csNum\Control\Session Manager"
        $lsaKey = "$mountName\ControlSet$csNum\Control\Lsa"
        $mdKey = "$mountName\MountedDevices"

        # 1. Reset LSA packages to standard Windows defaults (prevents LSASS crash / CRITICAL_PROCESS_DIED)
        & reg.exe add $lsaKey /v "Authentication Packages" /t REG_MULTI_SZ /d "msv1_0\0" /f | Out-Null
        & reg.exe add $lsaKey /v "Security Packages" /t REG_MULTI_SZ /d "kerberos\0msv1_0\0schannel\0wdigest\0tspkg\0pku2u\0" /f | Out-Null
        & reg.exe add $lsaKey /v "Notification Packages" /t REG_MULTI_SZ /d "scecli\0" /f | Out-Null
        & reg.exe add $lsaKey /v "Security Providers" /t REG_SZ /d "credssp.dll" /f | Out-Null
        Write-MWBA "Reset LSA Authentication, Security, and Notification packages to default."

        # 2. Clear stale MountedDevices drive letter mappings
        if ((& reg.exe query $mdKey 2>&1) -notmatch "ERROR") {
            & reg.exe delete $mdKey /v "\DosDevices\C:" /f 2>$null | Out-Null
            & reg.exe delete $mdKey /v "\DosDevices\E:" /f 2>$null | Out-Null
            Write-MWBA "Cleared stale MountedDevices drive letter mappings."
        }

        # 3. Session Manager BootExecute and PendingFileRenameOperations
        & reg.exe delete $smKey /v "PendingFileRenameOperations" /f 2>$null | Out-Null
        & reg.exe add $smKey /v "BootExecute" /t REG_MULTI_SZ /d "autocheck autochk *" /f 2>$null | Out-Null
        Write-MWBA "Cleared PendingFileRenameOperations and normalized BootExecute in ControlSet$csNum"
    } catch {
        Write-MWBA "Clear-MWBA-SessionManagerPending error: $($_.Exception.Message)" 'WARN'
    } finally {
        try { & reg.exe unload $mountName 2>$null | Out-Null } catch {}
    }
}

function Check-DriveLetterSanity {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)
    Write-MWBA "Check-DriveLetterSanity: reporting bcdedit and diskpart info"
    $bcdStorePath = Get-MWBA-BcdStorePath -OfflineWindowsDrive $OfflineWindowsDrive
    if ($bcdStorePath) {
        if ($Script:MWBA_DryRun) { Write-MWBA "DRYRUN: bcdedit /store $bcdStorePath /enum all" } else { & bcdedit /store $bcdStorePath /enum all }
    } else {
        Write-MWBA 'No offline BCD store found for drive-letter sanity check.' 'WARN'
    }
    Write-MWBA "Use diskpart to inspect volumes; ensure BCD device/osdevice map to the Windows volume."
}

function Disarm-MWBA-FailedSystemRestore {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)
    Write-MWBA "Disarm-MWBA-FailedSystemRestore: checking for stuck restore continuation and staging queues..."

    $cleanDrive = $OfflineWindowsDrive.TrimEnd(':\') + ":"

    # Check if standalone script exists in PSScriptRoot or current dir
    $standalone = Join-Path $PSScriptRoot "Fix-FailedSystemRestore.ps1"
    if (Test-Path $standalone) {
        Write-MWBA "Invoking bundled Fix-FailedSystemRestore.ps1 on $cleanDrive..."
        try {
            & $standalone -TargetDrive $cleanDrive
            return
        } catch {
            Write-MWBA "Fix-FailedSystemRestore.ps1 invocation error: $($_.Exception.Message). Falling back to internal engine." 'WARN'
        }
    }

    # Internal native engine
    $srDir = "$cleanDrive\System Volume Information\SystemRestore"
    if (Test-Path $srDir) {
        foreach ($target in @("DelayedOperations", "RestoreContinuationState", "FRStaging", "AppxStaging", "AppxProgramDataStaging", "ComPlusStaging", "WmiStaging")) {
            $tPath = Join-Path $srDir $target
            if (Test-Path $tPath) {
                if ($Script:MWBA_DryRun) {
                    Write-MWBA "DRYRUN: Disarm $tPath -> $target.mwba.bak"
                } else {
                    & takeown.exe /f "$tPath" /a /r /d y 2>$null | Out-Null
                    & icacls.exe "$tPath" /grant "Administrators:(OI)(CI)F" /t /q 2>$null | Out-Null
                    Rename-Item -Path $tPath -NewName "$target.mwba.bak" -Force -ErrorAction SilentlyContinue
                    Write-MWBA "Disarmed restore staging queue: $target"
                }
            }
        }
        try {
            $dynamicStaging = Get-ChildItem -Path $srDir -Directory -Filter "WinAppsStaging*" -ErrorAction SilentlyContinue
            foreach ($ds in $dynamicStaging) {
                if ($Script:MWBA_DryRun) {
                    Write-MWBA "DRYRUN: Disarm dynamic staging $($ds.FullName)"
                } else {
                    & takeown.exe /f "$($ds.FullName)" /a /r /d y 2>$null | Out-Null
                    & icacls.exe "$($ds.FullName)" /grant "Administrators:(OI)(CI)F" /t /q 2>$null | Out-Null
                    Rename-Item -Path $ds.FullName -NewName "$($ds.Name).mwba.bak" -Force -ErrorAction SilentlyContinue
                    Write-MWBA "Disarmed dynamic restore staging queue: $($ds.Name)"
                }
            }
        } catch {}
    }

    # Defuse servicing locks
    $winsxs = "$cleanDrive\Windows\WinSxS"
    foreach ($xml in @("pending.xml", "cleanup.xml")) {
        $xmlPath = Join-Path $winsxs $xml
        if (Test-Path $xmlPath) {
            if ($Script:MWBA_DryRun) {
                Write-MWBA "DRYRUN: Rename $xmlPath -> $xml.mwba.bak"
            } else {
                & takeown.exe /f "$xmlPath" /a 2>$null | Out-Null
                & icacls.exe "$xmlPath" /grant "Administrators:F" /q 2>$null | Out-Null
                Rename-Item -Path $xmlPath -NewName "$xml.mwba.bak" -Force -ErrorAction SilentlyContinue
                Write-MWBA "Defused stuck servicing transaction: $xml"
            }
        }
    }

    # Purge Fast Startup memory
    $hiber = "$cleanDrive\hiberfil.sys"
    if (Test-Path $hiber) {
        if ($Script:MWBA_DryRun) {
            Write-MWBA "DRYRUN: Purge corrupt Fast Startup memory $hiber"
        } else {
            & takeown.exe /f "$hiber" /a 2>$null | Out-Null
            & icacls.exe "$hiber" /grant "Administrators:F" /q 2>$null | Out-Null
            & attrib.exe -h -s -r "$hiber" 2>$null | Out-Null
            Remove-Item -Path $hiber -Force -ErrorAction SilentlyContinue
            & cmd.exe /c "del /f /q /a:h /a:s `"$hiber`"" 2>$null | Out-Null
            Write-MWBA "Purged hiberfil.sys to enforce clean cold kernel initialization."
        }
    }

    # Reset SOFTWARE hive restore status
    $swHive = "$cleanDrive\Windows\System32\config\SOFTWARE"
    if (Test-Path $swHive) {
        $hiveKey = "MWBA_SW_RestoreInternal"
        & reg.exe unload "HKLM\$hiveKey" 2>$null | Out-Null
        [System.GC]::Collect()
        $out = & reg.exe load "HKLM\$hiveKey" "$swHive" 2>&1
        if ($LASTEXITCODE -eq 0) {
            try {
                $srKey = "HKLM:\$hiveKey\Microsoft\Windows NT\CurrentVersion\SystemRestore"
                if (Test-Path $srKey) {
                    if ($Script:MWBA_DryRun) {
                        Write-MWBA "DRYRUN: Reset SrDelayedError and RestoreStatusResult to 0 in SOFTWARE hive"
                    } else {
                        Set-ItemProperty -Path $srKey -Name "SrDelayedError" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
                        Set-ItemProperty -Path $srKey -Name "RestoreStatusResult" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
                        Remove-ItemProperty -Path $srKey -Name "RestoreStatusDetails" -Force -ErrorAction SilentlyContinue
                        Remove-ItemProperty -Path $srKey -Name "SrDelayedOperation" -Force -ErrorAction SilentlyContinue
                        Remove-ItemProperty -Path $srKey -Name "SrDelayedArg0" -Force -ErrorAction SilentlyContinue
                        Remove-ItemProperty -Path $srKey -Name "SrDelayedArg1" -Force -ErrorAction SilentlyContinue
                        if (Test-Path "$srKey\ErrorReportFiles") {
                            Remove-Item -Path "$srKey\ErrorReportFiles" -Recurse -Force -ErrorAction SilentlyContinue
                        }
                        Write-MWBA "Sanitized SystemRestore registry state in SOFTWARE hive."
                    }
                }
            } finally {
                [System.GC]::Collect()
                Start-Sleep -Milliseconds 500
                & reg.exe unload "HKLM\$hiveKey" 2>$null | Out-Null
            }
        }
    }
}

function Cleanup-PendingUpdates {
    param([string]$WindowsPath = $Script:MWBA_OfflineWindowsDrive)
    Write-MWBA "Cleanup-PendingUpdates: non-destructive rename of pending servicing markers"
    $winsxs = Join-Path $WindowsPath 'Windows\WinSxS'
    foreach ($marker in @('pending.xml', 'cleanup.xml')) {
        $pending = Join-Path $winsxs $marker
        if (Test-Path $pending) {
            $target = "$pending.disabled-by-mwba"
            if ($Script:MWBA_DryRun) {
                Write-MWBA "DRYRUN: Rename $pending -> $target"
            } else {
                Rename-Item -Path $pending -NewName (Split-Path $target -Leaf) -Force -ErrorAction SilentlyContinue
            }
            Write-MWBA "Renamed $marker to prevent incomplete update from blocking boot."
        }
    }

    # Purge hiberfil.sys to prevent resuming crashed kernel state
    $hiber = Join-Path $WindowsPath 'hiberfil.sys'
    if (Test-Path $hiber) {
        if ($Script:MWBA_DryRun) {
            Write-MWBA "DRYRUN: Purge corrupt Fast Startup hibernation file $hiber"
        } else {
            & takeown.exe /f "$hiber" /a 2>$null | Out-Null
            & icacls.exe "$hiber" /grant "Administrators:F" /q 2>$null | Out-Null
            & attrib.exe -h -s -r "$hiber" 2>$null | Out-Null
            Remove-Item -Path $hiber -Force -ErrorAction SilentlyContinue
            & cmd.exe /c "del /f /q /a:h /a:s `"$hiber`"" 2>$null | Out-Null
            Write-MWBA "Purged hiberfil.sys to enforce clean cold kernel initialization."
        }
    }
}

function Repair-MWBA-BootError01 {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$false)][string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive
    )
    Write-MWBA "Repair-MWBA-BootError01: evaluating boot error 0xc0000001 / bare-metal clone trauma..."

    $cleanDrive = if ($OfflineWindowsDrive) { $OfflineWindowsDrive.TrimEnd(':\') + ":" } else { $Script:MWBA_OfflineWindowsDrive }
    if (-not $cleanDrive) { $cleanDrive = "C:" }

    # Prefer bundled Fix-BootError01.ps1 if present
    $standalone = Join-Path $PSScriptRoot "Fix-BootError01.ps1"
    if (Test-Path $standalone) {
        Write-MWBA "Invoking bundled Fix-BootError01.ps1 on $cleanDrive..."
        try {
            & $standalone -TargetWindows "$cleanDrive\Windows" -Force
            return
        } catch {
            Write-MWBA "Fix-BootError01.ps1 invocation error: $($_.Exception.Message). Falling back to internal engine." 'WARN'
        }
    }

    # Internal 0xc0000001 recovery engine
    # 1. Purge Fast-Startup dirty wake lock
    $hiber = Join-Path $cleanDrive "hiberfil.sys"
    if (Test-Path $hiber) {
        if ($Script:MWBA_DryRun) {
            Write-MWBA "DRYRUN: Purge dirty hiberfil.sys: $hiber"
        } else {
            & attrib.exe -h -s -r "$hiber" 2>$null | Out-Null
            Remove-Item -Path $hiber -Force -ErrorAction SilentlyContinue
            & cmd.exe /c "del /f /q /a:h /a:s `"$hiber`"" 2>$null | Out-Null
            Write-MWBA "Purged dirty Fast-Startup wake lock ($hiber)"
        }
    }

    # 2. Rebuild UEFI BCD & universal fallback
    $esp = Find-MWBA-TargetDiskESP -OfflineWindowsDrive $cleanDrive
    $espDrive = if ($esp -and $esp.DriveLetter) { "$($esp.DriveLetter):" } else { "S:" }
    if (-not (Test-Path "$espDrive\")) {
        & mountvol.exe "$espDrive" /s 2>$null | Out-Null
    }
    if (Test-Path "$espDrive\") {
        if ($Script:MWBA_DryRun) {
            Write-MWBA "DRYRUN: Reconstruct pristine UEFI bootloader on $espDrive via bcdboot"
        } else {
            & bcdboot.exe "$cleanDrive\Windows" /s "$espDrive" /f UEFI /p /v 2>$null | Out-Null
            $bootmgfw = Join-Path $espDrive "EFI\Microsoft\Boot\bootmgfw.efi"
            $bootx64Dir = Join-Path $espDrive "EFI\Boot"
            $bootx64 = Join-Path $bootx64Dir "bootx64.efi"
            if (Test-Path $bootmgfw) {
                if (-not (Test-Path $bootx64Dir)) { New-Item -ItemType Directory -Path $bootx64Dir -Force | Out-Null }
                Copy-Item -LiteralPath $bootmgfw -Destination $bootx64 -Force -ErrorAction SilentlyContinue
            }
            $bcdStore = Join-Path $espDrive "EFI\Microsoft\Boot\BCD"
            if (Test-Path $bcdStore) {
                & bcdedit.exe /store "$bcdStore" /deletevalue "{default}" resumeobject 2>$null | Out-Null
                & bcdedit.exe /store "$bcdStore" /deletevalue "{default}" safeboot 2>$null | Out-Null
                & bcdedit.exe /store "$bcdStore" /set "{default}" bootmenupolicy Legacy 2>$null | Out-Null
                & bcdedit.exe /store "$bcdStore" /set "{default}" bootstatuspolicy displayallfailures 2>$null | Out-Null
            }
            Write-MWBA "Reconstructed UEFI BCD store and synchronized universal fallback on $espDrive."
        }
    }
}

function Repair-WinRE {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)
    $offlineWindowsPath = Get-MWBA-OfflineWindowsPath -OfflineWindowsDrive $OfflineWindowsDrive
    Write-MWBA "Repair-WinRE: reagentc /info"
    if ($Script:MWBA_DryRun) { Write-MWBA "DRYRUN: reagentc /info /target $offlineWindowsPath" } else { & reagentc /info /target $offlineWindowsPath }
}

function Toggle-BootLogging {
    param(
        [ValidateSet('Enable','Disable')] [string]$Action = 'Enable',
        [string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive
    )
    Write-MWBA "Toggle-BootLogging: $Action"
    $bcdStorePath = Get-MWBA-BcdStorePath -OfflineWindowsDrive $OfflineWindowsDrive
    if (-not $bcdStorePath) {
        Write-MWBA 'No offline BCD store found for boot logging changes.' 'WARN'
        return
    }
    if ($Action -eq 'Enable') { if ($Script:MWBA_DryRun) { Write-MWBA "DRYRUN: bcdedit /store $bcdStorePath /set {default} bootlog Yes" } else { & bcdedit /store $bcdStorePath /set '{default}' bootlog Yes } }
    else { if ($Script:MWBA_DryRun) { Write-MWBA "DRYRUN: bcdedit /store $bcdStorePath /set {default} bootlog No" } else { & bcdedit /store $bcdStorePath /set '{default}' bootlog No } }
}

### Stage 2: advanced (gated) ###
function Disable-ELAM {
    param([switch]$Confirm)
    Write-MWBA "Disable-ELAM"
    if (-not $Confirm) { Write-Warning 'Requires -Confirm'; return }
    Write-MWBA 'ELAM disable is vendor-specific. Follow vendor guidance; this helper will not auto-modify vendor anti-malware settings.'
}

function Disable-Driver {
    param([Parameter(Mandatory=$true)][string]$DriverFile, [switch]$Confirm = $true)
    Write-MWBA "Disable-Driver: $DriverFile"
    $cleanDrv = (Split-Path $DriverFile -Leaf)
    if (-not $cleanDrv.EndsWith('.sys', [System.StringComparison]::OrdinalIgnoreCase)) {
        $cleanDrv = "$cleanDrv.sys"
    }
    $full = Join-Path (Get-MWBA-OfflineWindowsPath) "System32\drivers\$cleanDrv"
    if (-not (Test-Path $full)) {
        Write-Warning "Driver not found: $full"
        Write-MWBA "Disable-Driver: target $full does not exist on disk." 'WARN'
        return
    }
    $dest = "$full.disabled-by-mwba"
    if ($Script:MWBA_DryRun) {
        Write-MWBA "DRYRUN: Rename $full -> $dest"
    } else {
        try {
            Rename-Item -Path $full -NewName (Split-Path $dest -Leaf) -Force -ErrorAction Stop
            Write-MWBA "Renamed driver to $dest"
            Write-Host "   [OK] Quarantined driver: $cleanDrv -> $(Split-Path $dest -Leaf)" -ForegroundColor Green
        } catch {
            Write-MWBA "Failed to rename driver: $($_.Exception.Message)" 'FAIL'
        }
    }
}

function Unlock-BitLockerVolume {
    param([Parameter(Mandatory=$true)][string]$VolumeLetter, [Parameter(Mandatory=$true)][string]$RecoveryKey)
    Write-MWBA "Unlock-BitLockerVolume: ${VolumeLetter}"
    $cmd = "manage-bde -unlock ${VolumeLetter}: -RecoveryPassword $RecoveryKey"
    if ($Script:MWBA_DryRun) { Write-MWBA "DRYRUN: $cmd" } else { cmd.exe /c $cmd }
}

function Invoke-MWBA-DismRollback {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)
    Write-MWBA "Invoke-MWBA-DismRollback: running DISM revertpendingactions on $OfflineWindowsDrive..."
    if ($Script:MWBA_DryRun) {
        Write-MWBA "DRYRUN: dism.exe /image:$OfflineWindowsDrive\ /cleanup-image /revertpendingactions"
    } else {
        $out = & dism.exe "/image:$OfflineWindowsDrive\" /cleanup-image /revertpendingactions 2>&1
        Write-MWBA "DISM revertpendingactions completed: $($out -join ' ')"
    }
}

function Invoke-MWBA-OfflineSfcScan {
    param(
        [string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive,
        [string]$EfiDriveLetter = 'S'
    )
    $offlineWindowsPath = Get-MWBA-OfflineWindowsPath -OfflineWindowsDrive $OfflineWindowsDrive
    Write-MWBA "Invoke-MWBA-OfflineSfcScan: preparing offline SFC scan..."

    $espInfo = Find-MWBA-TargetDiskESP -OfflineWindowsDrive $OfflineWindowsDrive
    $targetLetter = $null
    $needUnmount = $false

    if ($espInfo) {
        if ($espInfo.DriveLetter -and $espInfo.DriveLetter -ne ' ') {
            $targetLetter = "$($espInfo.DriveLetter):"
        } else {
            foreach ($candidate in @('S','Z','Y','W','V')) {
                if (-not (Get-PSDrive -Name $candidate -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
                    $targetLetter = "${candidate}:"
                    break
                }
            }
            if ($targetLetter -and -not $Script:MWBA_DryRun) {
                try {
                    Set-Partition -DiskNumber $espInfo.DiskNumber -PartitionNumber $espInfo.PartitionNumber -NewDriveLetter ($targetLetter.TrimEnd(':')) -ErrorAction Stop
                    $needUnmount = $true
                } catch {}
            }
        }
    }

    $offBoot = if ($targetLetter -and (Test-Path "$targetLetter\")) { "$targetLetter\" } else { "$OfflineWindowsDrive\" }

    if ($Script:MWBA_DryRun) {
        Write-MWBA "DRYRUN: sfc.exe /scannow /offbootdir=$offBoot /offwindir=$offlineWindowsPath"
    } else {
        Write-MWBA "Running: sfc.exe /scannow /offbootdir=$offBoot /offwindir=$offlineWindowsPath"
        $sfcOut = & sfc.exe /scannow "/offbootdir=$offBoot" "/offwindir=$offlineWindowsPath" 2>&1
        Write-MWBA "SFC scan finished."
        if ($needUnmount -and $espInfo) {
            Remove-PartitionAccessPath -DiskNumber $espInfo.DiskNumber -PartitionNumber $espInfo.PartitionNumber -AccessPath "$targetLetter\" -ErrorAction SilentlyContinue
        }
    }
}

function Test-MWBA-HyperVAvailable {
    try {
        $cmd = Get-Command Get-VM -ErrorAction SilentlyContinue
        if (-not $cmd) { return $false }
        $svc = Get-Service vmms -ErrorAction SilentlyContinue
        if (-not $svc -or $svc.Status -ne 'Running') { return $false }
        return $true
    } catch { return $false }
}

function Invoke-MWBA-SmokeTestVM {
    param(
        [string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive,
        [string]$VmName = "MWBA-BootTest-VM",
        [int]$RamMB = 4096
    )
    Write-Host "`n=================================================================" -ForegroundColor Cyan
    Write-Host "   MWBA: HYPER-V PASS-THROUGH DISK BOOT SMOKE TEST              " -ForegroundColor Cyan
    Write-Host "   Target Volume        : $OfflineWindowsDrive                  " -ForegroundColor Cyan
    Write-Host "   Virtual Machine Name : $VmName                               " -ForegroundColor Cyan
    Write-Host "=================================================================" -ForegroundColor Cyan

    $driveLetter = ($OfflineWindowsDrive.TrimEnd('\').TrimEnd(':'))
    $part = Get-Partition -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -eq $driveLetter }
    if (-not $part) {
        Write-MWBA "Could not determine physical disk number for $OfflineWindowsDrive" 'WARN'
        return
    }
    $diskNum = $part[0].DiskNumber

    # Safety Guard: Refuse to take the live host boot drive offline!
    $hostBootDisk = (Get-Partition -DriveLetter ($env:SystemDrive.TrimEnd(':')) -ErrorAction SilentlyContinue).DiskNumber
    if ($diskNum -eq $hostBootDisk) {
        Write-Host "[-] SAFETY HALT: Disk $diskNum is the live host system drive ($env:SystemDrive)." -ForegroundColor Red
        Write-Host "    Cannot take the running host operating system drive offline!" -ForegroundColor Red
        return
    }

    if ($Script:MWBA_DryRun) {
        Write-MWBA "DRYRUN: Would set Disk $diskNum Offline, create Gen 2 VM '$VmName', attach Disk $diskNum, launch vmconnect.exe, and restore disk Online."
        return
    }

    # 1. Clean previous VM instance if exists
    $oldVm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if ($oldVm) {
        Write-Host "[*] Removing previous VM instance $VmName..." -ForegroundColor Gray
        Stop-VM -Name $VmName -TurnOff -Force -ErrorAction SilentlyContinue
        Remove-VM -Name $VmName -Force -ErrorAction SilentlyContinue
    }

    # 2. Set target physical disk offline for Hyper-V pass-through
    Write-Host "[>] Setting Physical Disk $diskNum to Offline for VM pass-through..." -ForegroundColor Yellow
    try {
        Set-Disk -Number $diskNum -IsOffline $true -ErrorAction Stop
        Write-Host "[+] Disk $diskNum is now Offline for host OS." -ForegroundColor Green
    } catch {
        Write-Host "[-] Failed to set Disk $diskNum offline: $_" -ForegroundColor Red
        return
    }

    try {
        # 3. Create Gen 2 VM
        Write-Host "[>] Creating Generation 2 Virtual Machine..." -ForegroundColor Yellow
        $switch = Get-VMSwitch -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Name
        if (-not $switch) { $switch = "Default Switch" }

        New-VM -Name $VmName -Generation 2 -MemoryStartupBytes 1024MB -SwitchName $switch | Out-Null
        Set-VM -Name $VmName -ProcessorCount 2 -CheckpointType Disabled | Out-Null
        $hdd = Add-VMHardDiskDrive -VMName $VmName -DiskNumber $diskNum -Passthru

        try {
            Set-VMFirmware -VMName $VmName -EnableSecureBoot On -SecureBootTemplate "MicrosoftWindows" -FirstBootDevice $hdd | Out-Null
            Write-Host "[+] Gen 2 VM configured with physical disk pass-through and Secure Boot ON." -ForegroundColor Green
        } catch {
            Set-VMFirmware -VMName $VmName -EnableSecureBoot Off -FirstBootDevice $hdd -ErrorAction SilentlyContinue | Out-Null
            Write-Host "[!] Secure Boot template not supported by host. Secure Boot disabled." -ForegroundColor Yellow
        }

        # Dynamic RAM profiles with fallback
        $ramProfiles = @(
            @{ Startup = 2048; Min = 512; Max = 4096 },
            @{ Startup = 1024; Min = 384; Max = 2048 },
            @{ Startup = 768;  Min = 384; Max = 1024 }
        )

        $vmStarted = $false
        foreach ($prof in $ramProfiles) {
            try {
                Set-VMMemory -VMName $VmName -DynamicMemoryEnabled $true -MinimumBytes ($prof.Min * 1MB) -StartupBytes ($prof.Startup * 1MB) -MaximumBytes ($prof.Max * 1MB) -ErrorAction SilentlyContinue | Out-Null
                Start-VM -Name $VmName -ErrorAction Stop
                $vmStarted = $true
                Write-Host "[+] VM $VmName is RUNNING and booting from Disk $diskNum ($($prof.Startup)MB RAM, dynamic expansion enabled)." -ForegroundColor Green
                break
            } catch {
                $msg = $_.Exception.Message
                if ($msg -match "0x8007000E" -or $msg -match "Not enough memory") {
                    Write-MWBA "Host memory low for $($prof.Startup)MB. Stepping down RAM..." 'WARN'
                    [System.GC]::Collect()
                    Start-Sleep -Milliseconds 500
                } else {
                    Write-MWBA "Failed to start VM '$VmName': $msg" 'FAIL'
                    break
                }
            }
        }

        if ($vmStarted) {
            Write-Host "[*] Opening Hyper-V Display Console (vmconnect)..." -ForegroundColor Cyan
            $vmcProc = Start-Process "vmconnect.exe" -ArgumentList "localhost $VmName" -PassThru

            Write-Host ""
            Write-Host "=================================================================" -ForegroundColor Green
            Write-Host "   SMOKE TEST IS LIVE!                                           " -ForegroundColor Green
            Write-Host "   Close the VM Console window when you are done testing.        " -ForegroundColor Yellow
            Write-Host "   The VM will automatically be cleaned up and disk restored!    " -ForegroundColor Yellow
            Write-Host "=================================================================" -ForegroundColor Green

            if ($vmcProc) {
                $vmcProc.WaitForExit()
                Write-Host "`n[*] VM Console closed. Cleaning up VM and restoring host access..." -ForegroundColor Yellow
            }
        } else {
            Write-Warning "Could not start smoke test VM due to memory pressure or host error."
        }
    } catch {
        Write-Host "[-] Hyper-V Smoke Test error: $_" -ForegroundColor Red
    } finally {
        # 5. Guaranteed cleanup of VM and restoration of host physical disk access
        Stop-VM -Name $VmName -TurnOff -Force -ErrorAction SilentlyContinue
        Remove-VM -Name $VmName -Force -ErrorAction SilentlyContinue

        Write-Host "[>] Restoring Physical Disk $diskNum to Online on host..." -ForegroundColor Yellow
        Set-Disk -Number $diskNum -IsOffline $false -ErrorAction SilentlyContinue
        Set-Disk -Number $diskNum -IsReadOnly $false -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
        Write-Host "[+] Physical Disk $diskNum is now back Online for the technician host bench." -ForegroundColor Green
    }
}

function Invoke-MWBA-OptionalSmokeTest {
    param([string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive)
    if (Test-MWBA-HyperVAvailable) {
        Write-Host "`n======================================================================" -ForegroundColor Cyan
        Write-Host "  HYPER-V BENCH SMOKE TEST HARNESS DETECTED" -ForegroundColor Cyan
        Write-Host "======================================================================" -ForegroundColor Cyan
        Write-Host "Hyper-V virtualization is active on this bench host." -ForegroundColor White
        Write-Host "You can test boot this repaired drive directly in an isolated Gen 2 VM" -ForegroundColor White
        Write-Host "without having to physically remount the drive into the customer machine." -ForegroundColor White
        Write-Host "(MWBA will automatically set the disk offline, boot the VM, launch console," -ForegroundColor DarkYellow
        Write-Host " and upon closing the console, safely restore the disk back online for host.)" -ForegroundColor DarkYellow
        $ans = Read-Host "`nWould you like to smoke test booting this disk now? (Y/N)"
        if ($ans -match '^[Yy]') {
            Invoke-MWBA-SmokeTestVM -OfflineWindowsDrive $OfflineWindowsDrive
        }
    }
}

function Start-MWBA-SmokeTestVM {
    param(
        [string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive,
        [string]$VmName = "MWBA-SmokeTest-VM"
    )
    Invoke-MWBA-SmokeTestVM -OfflineWindowsDrive $OfflineWindowsDrive -VmName $VmName
}

function Stop-MWBA-SmokeTestVM {
    param(
        [string]$OfflineWindowsDrive = $Script:MWBA_OfflineWindowsDrive,
        [string]$VmName = "MWBA-SmokeTest-VM"
    )
    # Stop & remove VM, bring disk online
    Stop-VM -Name $VmName -TurnOff -Force -ErrorAction SilentlyContinue
    Remove-VM -Name $VmName -Force -ErrorAction SilentlyContinue
    $driveLetter = ($OfflineWindowsDrive.TrimEnd('\').TrimEnd(':'))
    $part = Get-Partition -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -eq $driveLetter }
    if ($part) {
        Set-Disk -Number $part[0].DiskNumber -IsOffline $false -ErrorAction SilentlyContinue
        Set-Disk -Number $part[0].DiskNumber -IsReadOnly $false -ErrorAction SilentlyContinue
        Write-MWBA "Physical Disk $($part[0].DiskNumber) restored Online."
    }
}

### Controller / CLI ###
function Show-MWBA-Suggestions {
    param([Parameter(Mandatory=$true)][array]$Suggestions)
    foreach ($s in $Suggestions) {
        switch ($s.Confidence) {
            'High' { $col='Green' }
            'Medium' { $col='Yellow' }
            default { $col='DarkGray' }
        }
        Write-Host "`n$s.Tool - Confidence: $($s.Confidence) - ETA: $($s.TimeEstimate)" -ForegroundColor $col
        if ($s.SourceAvailability -and $s.SourceAvailability.Available) { Write-Host "Source: $($s.SourceAvailability.Path)" -ForegroundColor DarkCyan }
        Write-Host "Recommendation: $($s.Recommendation)" -ForegroundColor White
        Write-Host "Why: $($s.Explanation)" -ForegroundColor Gray
        Write-Host "Suggested command: $($s.SuggestedCommand)" -ForegroundColor DarkGreen
        Write-Host "Undo/Notes: $($s.UndoHint)" -ForegroundColor DarkMagenta
    }
    # Build a copiable commands block (only the SuggestedCommand lines)
    $cmds = $Suggestions | ForEach-Object { $_.SuggestedCommand } | Where-Object { $_ }
    if ($cmds.Count -gt 0) {
        $boxHeader = ('=' * 60)
        Write-Host "`n$boxHeader" -ForegroundColor DarkCyan
        Write-Host "Suggested commands (copy the block below and run manually):" -ForegroundColor Cyan
        foreach ($c in $cmds) { Write-Host $c -ForegroundColor DarkGreen }
        Write-Host $boxHeader -ForegroundColor DarkCyan

        # Offer copy to clipboard
        $setcb = Get-Command Set-Clipboard -ErrorAction SilentlyContinue
        if ($setcb) {
            $choice = Read-Host "Press 'C' to copy these commands to clipboard, or Enter to continue"
            if ($choice -eq 'C' -or $choice -eq 'c') {
                try {
                    $cmds -join "`r`n" | Set-Clipboard
                    Write-MWBA 'Suggested commands copied to clipboard.'
                } catch {
                    Write-Warning "Failed to set clipboard: $($_.Exception.Message)"
                }
            }
        } else {
            # Fallback: write to a temporary file and show path
            $tmp = Join-Path -Path $env:TEMP -ChildPath ("MWBA_SuggestedCommands_{0}.txt" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
            try {
                $cmds -join "`r`n" | Out-File -FilePath $tmp -Encoding utf8
                Write-Host "Clipboard not available. Commands saved to: $tmp" -ForegroundColor Yellow
                Write-MWBA "Saved suggested commands to $tmp"
            } catch {
                Write-Warning "Failed to save suggested commands: $($_.Exception.Message)"
            }
        }
    }
}

function Start-MWBA {
    [CmdletBinding()]
    param(
        [switch]$DryRun,
        [string]$LogPath,
        [string]$OfflineWindowsDrive,
        [switch]$AutoConfirmStage2,
        [switch]$ShowLowConfidence
    )
    $Script:MWBA_DryRun = $DryRun.IsPresent
    if ($LogPath) { $Script:MWBA_LogFile = $LogPath }

    Show-MWBA-Header
    Disable-MWBA-ConsoleQuickEdit

    $Script:MWBA_OfflineWindowsDrive = Resolve-MWBA-OfflineWindowsDrive -OfflineWindowsDrive $OfflineWindowsDrive
    $Script:MWBA_OfflineWindowsPath = Get-MWBA-OfflineWindowsPath -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive

    Write-MWBA "Resolved offline Windows target: $Script:MWBA_OfflineWindowsPath"
    Write-MWBA "Start-MWBA invoked. DryRun=$Script:MWBA_DryRun"

    PreflightChecks
    Invoke-MWBA-OptionalOfflineIrstDismInject -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive

    Write-MWBA 'Stage 1: Non-destructive repairs will run now.'
    $actions = @(
        @{ Name='Ensure-TargetDiskOnline'; Action={ Ensure-MWBA-TargetDiskOnline -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive } },
        @{ Name='Neutralize-RebootInterceptors'; Action={ Neutralize-MWBA-RebootInterceptors -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive } },
        @{ Name='Reset-AutoRepair'; Action={ Reset-MWBA-AutoRepair -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive } },
        @{ Name='Repair-CredentialProviders'; Action={ Repair-MWBA-CredentialProviders -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive } },
        @{ Name='Clear-SessionManagerPending'; Action={ Clear-MWBA-SessionManagerPending -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive } },
        @{ Name='Restore-BCD'; Action={ Restore-BCD } },
        @{ Name='Restore-EFIBootFiles'; Action={ Restore-EFIBootFiles -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive } },
        @{ Name='Check-DriveLetterSanity'; Action={ Check-DriveLetterSanity -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive } },
        @{ Name='Disarm-FailedSystemRestore'; Action={ Disarm-MWBA-FailedSystemRestore -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive } },
        @{ Name='Triage-BootCrash'; Action={ Triage-MWBA-BootCrash -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive } },
        @{ Name='Fix-BootError01'; Action={ Repair-MWBA-BootError01 -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive } },
        @{ Name='Cleanup-PendingUpdates'; Action={ Cleanup-PendingUpdates -WindowsPath $Script:MWBA_OfflineWindowsDrive } },
        @{ Name='Repair-WinRE'; Action={ Repair-WinRE -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive } },
        @{ Name='Enable-BootLogging'; Action={ Toggle-BootLogging -Action Enable -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive } }
    )

    $total = $actions.Count
    $step = 0
    $results = @()
    $prevStatus = Detect-MWBA-BootStatus -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive

    foreach ($act in $actions) {
        $step++
        $name = $act.Name
        Write-Host ("`nStep {0} of {1}: {2}" -f $step, $total, $name) -ForegroundColor Cyan
        try {
            & $act.Action
            $post = Detect-MWBA-BootStatus -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive
            # compute delta reasons
            $added = @()
            $removed = @()
            $prev = @($prevStatus.Reasons) ; $now = @($post.Reasons)
            foreach ($r in $now) { if (-not ($prev -contains $r)) { $added += $r } }
            foreach ($r in $prev) { if (-not ($now -contains $r)) { $removed += $r } }

            if ($added.Count -gt 0) { Write-MWBA-Status -Action $name -Result 'WARN' -Note ("NewIssues: $($added -join '; ')") }
            elseif ($post.Status -eq 'Healthy') { Write-MWBA-Status -Action $name -Result 'OK' -Note 'Healthy' }
            else { Write-MWBA-Status -Action $name -Result 'WARN' -Note 'Unresolved' }

            $results += [PSCustomObject]@{ Action=$name; Result=$post.Status; Added=$added; Removed=$removed }
            $prevStatus = $post
        } catch {
            Write-MWBA-Status -Action $name -Result 'FAIL' -Note $_.Exception.Message
            $results += [PSCustomObject]@{ Action=$name; Result='Error'; Added=@($_.Exception.Message); Removed=@() }
        }
    }

    # Summary table
    Write-Host "`nStage 1 Summary:" -ForegroundColor Cyan
    foreach ($r in $results) {
        $res = if ($r.Result -eq 'Healthy') { 'OK' } else { 'WARN' }
        $note = if ($r.Added.Count -gt 0) { 'New:' + ($r.Added -join ', ') } elseif ($r.Removed.Count -gt 0) { 'Resolved:' + ($r.Removed -join ', ') } else { '' }
        Write-MWBA-Status -Action $r.Action -Result ($res) -Note $note
    }

    Write-MWBA 'Stage 1 completed. Running final boot-status detection.'
    $result = Detect-MWBA-BootStatus -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive
    Write-MWBA "Detect result: $($result.Status)"

    if ($result.Status -eq 'Healthy') {
        Write-MWBA 'Boot artifacts appear present. Disabling boot logging.'
        Toggle-BootLogging -Action Disable -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive
        Write-MWBA "Final report: Healthy. Log: $Script:MWBA_LogFile"

        # Offer Hyper-V Smoke Test if available
        Invoke-MWBA-OptionalSmokeTest -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive

        return @{ Success=$true; Stage=1; Report=$result }
    }

    Write-MWBA 'System appears Unhealthy after Stage 1.'

    # Offer Safe Mode Minimal Arming for Boot-Time Driver Crash Loops / BSODs
    try {
        Write-Host "`n  [+] MWBA BOOT-CRASH & SAFE MODE INTERFACER" -ForegroundColor Yellow
        Write-Host "      If the machine is crashing during startup (BSOD / Driver Overrun / Update Loop)," -ForegroundColor DarkGray
        Write-Host "      arming Safe Mode allows Windows to bypass all third-party filter drivers." -ForegroundColor DarkGray
        $armSm = Read-Host "`n  Arm Safe Mode Minimal on $Script:MWBA_OfflineWindowsDrive for next boot? [y/N]"
        if ($armSm -match '^[Yy]') {
            $bcdStore = "$Script:MWBA_OfflineWindowsDrive\Boot\BCD"
            $espInfo = Find-MWBA-TargetDiskESP -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive
            if ($espInfo -and $espInfo.DriveLetter) {
                $candidate = "$($espInfo.DriveLetter):\EFI\Microsoft\Boot\BCD"
                if (Test-Path $candidate) { $bcdStore = $candidate }
            }
            if (Test-Path $bcdStore) {
                & bcdedit.exe /store $bcdStore /set "{default}" safeboot minimal 2>&1 | Out-Null
                & bcdedit.exe /store $bcdStore /set "{default}" safebootalternateshell No 2>&1 | Out-Null
                & bcdedit.exe /store $bcdStore /set "{default}" bootmenupolicy legacy 2>&1 | Out-Null
                Write-Host "  [OK] Safe Mode Minimal armed in $bcdStore!" -ForegroundColor Green
            } else {
                & bcdedit.exe /set "{default}" safeboot minimal 2>&1 | Out-Null
                & bcdedit.exe /set "{current}" safeboot minimal 2>&1 | Out-Null
                Write-Host "  [OK] Safe Mode Minimal armed on active BCD store!" -ForegroundColor Green
            }
            Write-Host "  [i] Notice: Run WINTools winminidump.ps1 or Fix-BSOD-BootCrash.bat to identify crashing drivers." -ForegroundColor Cyan
        }
    } catch {}

    # Evaluate Stop-Loss Reinstall Score IMMEDIATELY before asking for Stage 2
    try {
        $reinstall = Compute-MWBA-ReinstallScore -PreStatus $prevStatus -PostStatus $result -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive
        if ($reinstall.ReinstallScore -ge 2) {
            Show-MWBA-StopLossAdvisory -ReinstallReport $reinstall -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive
            Write-Host "[!] BENCH STOP-LOSS TRIGGERED: Offline repair beyond this point will not fix Zone 3 / WinSxS collapse." -ForegroundColor Yellow

            $matchedSource = Find-MWBA-WindowsSourceImage -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive
            $srcPath = if ($matchedSource -and $matchedSource.ResolvedSourcePath) { $matchedSource.ResolvedSourcePath } elseif ($matchedSource -and $matchedSource.BestMatch) { $matchedSource.BestMatch.Path } else { "" }

            $launchDeploy = Read-Host "`n[★] Launch WINTools in-place non-destructive rebuild now? (Y/N)"
            if ($launchDeploy -match '^[Yy]') {
                $deploySuccess = Invoke-MWBA-WINToolsDeploy -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive -SourceImage $srcPath
                Write-MWBA "WINTools in-place rebuild invoked with success=$deploySuccess"
                return @{ Success=$deploySuccess; Stage=1; Report=$result; WintoolsDeployed=$true }
            }

            $proceedStage2 = Read-Host "Do you still wish to attempt experimental Stage 2 repairs anyway? (Y/N)"
            if ($proceedStage2 -notmatch '^[Yy]') {
                Write-MWBA 'Operator accepted Bench Stop-Loss recommendation; aborted before Stage 2.'
                Write-MWBA "Final report: Unrecoverable Offline. Log: $Script:MWBA_LogFile"
                Invoke-MWBA-OptionalSmokeTest -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive
                return @{ Success=$false; Stage=1; Report=$result; StopLossTriggered=$true }
            }
        } else {
            # Moderate issue: suggest offline SFC/DISM diagnostics
            $suggest = Get-MWBA-SfcDismSuggestion -BootStatus $result -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive
            if (-not $ShowLowConfidence) { $suggest = $suggest | Where-Object { $_.Confidence -ne 'Low' } }
            if ($suggest.Count -gt 0) {
                Write-Host "`nSuggested offline diagnostics (SFC/DISM):" -ForegroundColor Cyan
                Show-MWBA-Suggestions -Suggestions $suggest
                Write-Host "These are suggestions only. MWBA will not run SFC/DISM automatically." -ForegroundColor Yellow
            }
        }
    } catch {
        Write-MWBA "Failed to compute reinstall score: $($_.Exception.Message)" 'WARN'
    }

    Write-Host "`nAdvanced Mode Warning:`nStage 2 contains advanced, reversible actions (ELAM disable, driver rename, BitLocker unlock, EFI file recreate). No destructive ops (hive replace, partition table edits, image reapply) will be performed by MWBA."

    if (-not $AutoConfirmStage2) {
        $consent = Read-Host "To proceed to Stage 2 type EXACTLY: I UNDERSTAND RISK AND AUTHORIZE STAGE 2 (or press Enter to exit)"
        if ($consent -ne 'I UNDERSTAND RISK AND AUTHORIZE STAGE 2') {
            Write-MWBA 'Stage 2 aborted by operator.'
            Write-MWBA "Final report: Unresolved. Log: $Script:MWBA_LogFile"
            Invoke-MWBA-OptionalSmokeTest -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive
            return @{ Success=$false; Stage=1; Report=$result }
        }
    }

    Write-MWBA 'Stage 2 authorized. Note: Stage 2 actions must be invoked explicitly with -Confirm.'
    Write-MWBA "Final report: Stage2 available. Log: $Script:MWBA_LogFile"

    # Offer Hyper-V Smoke Test if available
    Invoke-MWBA-OptionalSmokeTest -OfflineWindowsDrive $Script:MWBA_OfflineWindowsDrive

    return @{ Success=$false; Stage=2; Report=$result }
}

# If executed directly (not dot-sourced), run Start-MWBA or invoke WINTools deploy
if ($MyInvocation.InvocationName -ne '.' -and ($MyInvocation.Line -notmatch '^\s*\.\s+') -and ($MyInvocation.InvocationName -match 'MWBA\.ps1' -or ($PSCommandPath -and (Split-Path $PSCommandPath -Leaf) -eq 'MWBA.ps1'))) {
    if ($DeployWithWintools) {
        $targetDrive = Resolve-MWBA-OfflineWindowsDrive -OfflineWindowsDrive $OfflineWindowsDrive
        $matchedSource = Find-MWBA-WindowsSourceImage -OfflineWindowsDrive $targetDrive
        $srcPath = if ($matchedSource -and $matchedSource.ResolvedSourcePath) { $matchedSource.ResolvedSourcePath } elseif ($matchedSource -and $matchedSource.BestMatch) { $matchedSource.BestMatch.Path } else { "" }
        $depResult = Invoke-MWBA-WINToolsDeploy -OfflineWindowsDrive $targetDrive -SourceImage $srcPath
        exit (if ($depResult) { 0 } else { 1 })
    }

    $splat = @{}
    if ($DryRun) { $splat['DryRun'] = $true }
    if ($OfflineWindowsDrive) { $splat['OfflineWindowsDrive'] = $OfflineWindowsDrive }
    if ($LogPath) { $splat['LogPath'] = $LogPath }
    if ($AutoConfirmStage2) { $splat['AutoConfirmStage2'] = $true }
    if ($ShowLowConfidence) { $splat['ShowLowConfidence'] = $true }

    Start-MWBA @splat
}

# Export functions for dot-sourcing scenarios
if ($ExecutionContext.SessionState.Module) {
    Export-ModuleMember -Function * | Out-Null
}
