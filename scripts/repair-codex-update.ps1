[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [switch]$Apply,
    [switch]$RequireAdministrator,
    [switch]$SyncBundledRuntime,
    [string]$BundledRepairScript,
    [string]$LogPath,

    [ValidateRange(1, 60)]
    [int]$WaitSeconds = 10,

    [string]$PackageFamilyName = 'OpenAI.Codex_2p2nqsd0c76g0'
)

$ErrorActionPreference = 'Stop'

$isAdministrator = ([Security.Principal.WindowsPrincipal]([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Write-Host "Administrator privileges: $isAdministrator"
if ($Apply -and $RequireAdministrator -and -not $isAdministrator) {
    throw 'Repair aborted before stopping Codex: packaged-service registration requires Administrator. Open a standalone terminal as Administrator under the same Windows account and retry once. No automatic elevation was attempted.'
}

if ([string]::IsNullOrWhiteSpace($BundledRepairScript)) {
    $BundledRepairScript = Join-Path $PSScriptRoot '..\..\codex-windows-bundled-plugin-repair\scripts\Repair-CodexBundledPlugins.ps1'
}

if (-not (Test-Path -LiteralPath $BundledRepairScript -PathType Leaf)) {
    throw 'Bundled repair dependency missing. Install the sibling skill or supply -BundledRepairScript before updating.'
}
$gateScript = Join-Path $PSScriptRoot 'sync-bundled-runtime-before-start.ps1'
if (-not (Test-Path -LiteralPath $gateScript -PathType Leaf)) {
    throw 'Pre-start verification script missing. Nothing was changed.'
}
# -SyncBundledRuntime remains accepted for existing commands. The gate is now mandatory.

if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    throw 'This repair supports Windows only.'
}

function Get-ParentProcessChain {
    $chain = @()
    $processId = $PID
    $seen = @{}

    while ($processId -and -not $seen.ContainsKey($processId)) {
        $seen[$processId] = $true
        $process = Get-CimInstance Win32_Process -Filter "ProcessId=$processId" -ErrorAction SilentlyContinue
        if (-not $process) { break }

        $chain += [pscustomobject]@{
            Id = [int]$process.ProcessId
            Name = [string]$process.Name
        }
        $processId = [int]$process.ParentProcessId
    }

    return $chain
}

function Get-CodexDesktopProcesses {
    $items = foreach ($process in (Get-Process -Name ChatGPT -ErrorAction SilentlyContinue)) {
        $path = $null
        try { $path = $process.Path } catch { }

        if ($path -match '\\WindowsApps\\OpenAI\.Codex_') {
            [pscustomobject]@{
                Id = $process.Id
                ProcessName = $process.ProcessName
                Path = $path
            }
        }
    }
    return @($items)
}

function Close-CodexDesktopProcesses {
    param([object[]]$Processes)

    foreach ($process in $Processes) {
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
    }

    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    do {
        Start-Sleep -Milliseconds 500
        $remaining = @(Get-CodexDesktopProcesses)
    } while ($remaining.Count -gt 0 -and (Get-Date) -lt $deadline)

    if ($remaining.Count -gt 0) {
        throw "Codex desktop processes are still running after $WaitSeconds seconds. Fully close Codex before continuing."
    }

    # Allow child processes to exit and detect an immediate relaunch.
    Start-Sleep -Seconds 2
    if (@(Get-CodexDesktopProcesses).Count -gt 0) {
        throw 'Codex reopened while waiting for shutdown. Fully close it before continuing.'
    }
}

$packageBefore = Get-AppxPackage -Name OpenAI.Codex -ErrorAction SilentlyContinue
if (-not $packageBefore) {
    throw 'The OpenAI.Codex package is not registered for the current user.'
}

$desktopProcesses = @(Get-CodexDesktopProcesses)

Write-Host "Registered version: $($packageBefore.Version)"
Write-Host "Package status: $($packageBefore.Status)"
Write-Host "Codex desktop processes found: $($desktopProcesses.Count)"

if ($desktopProcesses.Count -gt 0) {
    $desktopProcesses | Select-Object Id, ProcessName, Path | Format-Table -AutoSize
}

if (-not $Apply) {
    Write-Host ''
    Write-Host 'Preview only. No processes were stopped and no package registration was changed.'
    Write-Host 'Plan: register the package, close the newly registered Codex desktop once if it reopens, synchronize configured relocated runtimes, independently verify all six files and package status, then permit manual startup.'
    Write-Host 'Verification also runs when the registered version does not advance. Apply saves a transcript; preview creates no files.'
    Write-Host 'Re-run from a standalone PowerShell or Windows Terminal with -Apply to continue.'
    return
}

$parentChain = @(Get-ParentProcessChain)
$codexAncestor = $parentChain | Where-Object {
    $_.Name -match '^(ChatGPT|codex|codex-code-mode-host)\.exe$'
} | Select-Object -First 1

if ($codexAncestor) {
    throw "Repair aborted: this PowerShell session is running under $($codexAncestor.Name). Run the script from a standalone Windows Terminal or PowerShell window."
}

$target = "highest staged package for $PackageFamilyName"
$operation = 'Stop the Codex desktop app, register the package, close the newly registered desktop once if it reopens during this update, back up and synchronize mismatched configured relocated runtimes and related existing config/user environment entries, and verify before startup'
if (-not $PSCmdlet.ShouldProcess($target, $operation)) {
    return
}

$transcriptStarted = $false
$phase = 'prepare execution log'
try {
    if ([string]::IsNullOrWhiteSpace($LogPath)) {
        $logDirectory = Join-Path $env:LOCALAPPDATA 'OpenAI\Codex\update-repair-logs'
        $logName = 'update-{0}-{1}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $LogPath = Join-Path $logDirectory $logName
    }
    $LogPath = [IO.Path]::GetFullPath($LogPath)
    if (Test-Path -LiteralPath $LogPath) { throw 'The transcript path already exists. Choose a new -LogPath; existing logs will not be overwritten.' }
    $logDirectory = Split-Path -Parent $LogPath
    if (-not (Test-Path -LiteralPath $logDirectory -PathType Container)) {
        New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
    }
    Start-Transcript -LiteralPath $LogPath -NoClobber -ErrorAction Stop | Out-Null
    $transcriptStarted = $true
    Write-Host "Execution log: $LogPath"
    Write-Host "Administrator privileges: $isAdministrator; starting version: $($packageBefore.Version)"
    $phase = 'close Codex'
    Close-CodexDesktopProcesses -Processes @(Get-CodexDesktopProcesses)

    $phase = 'register package'
    try {
        Add-AppxPackage -RegisterByFamilyName `
            -MainPackage $PackageFamilyName `
            -ForceTargetApplicationShutdown `
            -ErrorAction Stop
    } catch {
        throw "Package registration failed: $($_.Exception.Message)"
    }

    $packageAfter = Get-AppxPackage -Name OpenAI.Codex -ErrorAction Stop
    if (-not $packageAfter -or $packageAfter.Status.ToString() -ne 'Ok') {
        throw 'The registered package is missing or its status is not Ok.'
    }
    $advanced = [version]$packageAfter.Version -gt [version]$packageBefore.Version
    if ([version]$packageAfter.Version -lt [version]$packageBefore.Version) {
        throw 'Package version regressed. Do not start Codex.'
    }
    Write-Host "Registered version: $($packageAfter.Version). Runtime verification is pending; do not start Codex yet."

    $relaunchHandled = $false
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        $phase = 'check for post-registration relaunch'
        $reopened = @(Get-CodexDesktopProcesses)
        if ($reopened.Count -gt 0) {
            if ($relaunchHandled) { throw 'Codex reopened again. Fully close it and rerun the standalone pre-start gate.' }
            $livePackage = Get-AppxPackage -Name OpenAI.Codex -ErrorAction Stop
            if (-not $livePackage -or $livePackage.Version.ToString() -ne $packageAfter.Version.ToString() -or $livePackage.Status.ToString() -ne 'Ok') {
                throw 'The registered package changed or became unhealthy before relaunch recovery.'
            }
            $versionPattern = '\\OpenAI\.Codex_' + [regex]::Escape($packageAfter.Version.ToString()) + '_'
            if (@($reopened | Where-Object { $_.Path -notmatch $versionPattern }).Count -gt 0) {
                throw 'A desktop process belongs to an unexpected package version. Fully close Codex and inspect before continuing.'
            }
            $relaunchHandled = $true
            Write-Host "Codex reopened after registration. Closing $($reopened.Count) desktop process(es) once before runtime verification."
            Close-CodexDesktopProcesses -Processes $reopened
        }

        $phase = 'synchronize and verify runtime'
        # Capture both streams so Windows PowerShell does not hide redirected native stderr.
        $previousPreference = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $gateOutput = & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $gateScript -Apply -Json -BundledRepairScript $BundledRepairScript -ExpectedPackageVersion $packageAfter.Version.ToString() 2>&1
            $gateExitCode = $LASTEXITCODE
        }
        finally { $ErrorActionPreference = $previousPreference }
        $gateText = $gateOutput | Out-String
        if ($gateExitCode -ne 0) {
            Write-Host "Pre-start verification details (exit $gateExitCode):"
            if (-not [string]::IsNullOrWhiteSpace($gateText)) { Write-Host $gateText.TrimEnd() }
            if ($attempt -eq 1 -and -not $relaunchHandled -and $gateText -match 'CODEX_RUNTIME_RUNNING:' -and @(Get-CodexDesktopProcesses).Count -gt 0) {
                continue
            }
            throw "Pre-start verification failed (exit $gateExitCode). See the preceding details."
        }
        try { $gateResult = $gateText | ConvertFrom-Json -ErrorAction Stop }
        catch { throw "Pre-start verification returned no valid result: $($_.Exception.Message)" }
        if ($null -eq $gateResult -or $gateResult -is [array] -or $gateResult.SchemaVersion -ne 1 -or
            $gateResult.Outcome -ne 'Verified' -or $gateResult.RuntimeVerified -isnot [bool] -or $gateResult.RuntimeVerified -ne $true -or
            $gateResult.VerifiedFileCount -ne 6 -or $gateResult.RuntimeMode -notin @('Relocated', 'AppX') -or
            $gateResult.PackageVersion -ne $packageAfter.Version.ToString() -or $gateResult.PackageStatus -ne 'Ok') {
            throw 'Pre-start verification did not explicitly confirm the expected package and six runtime files.'
        }

        $phase = 'final package and process check'
        $finalPackage = Get-AppxPackage -Name OpenAI.Codex -ErrorAction Stop
        if (-not $finalPackage -or $finalPackage.Version.ToString() -ne $packageAfter.Version.ToString() -or
            $finalPackage.Status.ToString() -ne 'Ok') {
            throw 'The package changed or became unhealthy after runtime verification.'
        }
        if (@(Get-CodexDesktopProcesses).Count -eq 0) { break }
        if ($attempt -eq 2 -or $relaunchHandled) {
            throw 'Codex reopened again during verification. Fully close it and rerun the standalone pre-start gate.'
        }
    }

    [pscustomobject]@{
        Name = $finalPackage.Name
        PreviousVersion = $packageBefore.Version.ToString()
        CurrentVersion = $packageAfter.Version.ToString()
        Status = $packageAfter.Status.ToString()
        VersionAdvanced = $advanced
        RuntimeVerified = $true
        RuntimeMode = $gateResult.RuntimeMode
        LogPath = $LogPath
    } | Format-List

    Write-Host 'Pre-start checks passed.'
    if ($advanced) {
        Write-Host 'Codex update verified successfully. Start Codex manually; verify Browser/Chrome in a fresh task.'
    }
    else {
        Write-Host 'Current-version runtime verification passed; no version advance was observed. Start Codex manually. If an update is still expected, inspect Store diagnostics instead of repeating registration.'
    }
}
catch {
    Write-Host "UPDATE NOT VERIFIED. Failed phase: $phase. Do not start Codex."
    Write-Host 'A package may already have been registered; this does not mean its runtime is ready. Close Codex and use sync-bundled-runtime-before-start.ps1 after reviewing the error.'
    if ($transcriptStarted) { Write-Host "Preserve execution log: $LogPath" }
    Write-Host "Failure: $($_.Exception.Message)"
    throw
}
finally {
    if ($transcriptStarted) { Stop-Transcript -ErrorAction SilentlyContinue | Out-Null }
}
