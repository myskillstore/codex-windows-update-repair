[CmdletBinding()]
param(
    [switch]$Apply,
    [switch]$Json,
    [string]$BundledRepairScript,
    [string]$ExpectedPackageVersion
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$requiredNames = @('codex.exe', 'codex-code-mode-host.exe', 'node.exe', 'node_repl.exe', 'codex-command-runner.exe', 'codex-windows-sandbox-setup.exe')

if ([string]::IsNullOrWhiteSpace($BundledRepairScript)) {
    $BundledRepairScript = Join-Path $PSScriptRoot '..\..\codex-windows-bundled-plugin-repair\scripts\Repair-CodexBundledPlugins.ps1'
}
if (-not (Test-Path -LiteralPath $BundledRepairScript -PathType Leaf)) {
    throw 'Install codex-windows-bundled-plugin-repair alongside this skill, or supply -BundledRepairScript. Nothing was changed.'
}

function Get-BundledHealth {
    param([switch]$Repair)
    $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $BundledRepairScript, '-SkipCliInspection', '-Json')
    if ($Repair) { $arguments += '-RepairRuntimeDrift' } else { $arguments += '-InspectOnly' }
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = & powershell.exe @arguments 2>&1
        $helperExitCode = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $previousPreference }
    if ($helperExitCode -ne 0) {
        $details = ($output | Out-String).TrimEnd()
        $message = "Bundled runtime helper failed (exit $helperExitCode). Do not start Codex until reviewed."
        if ($details) { $message += [Environment]::NewLine + $details }
        # The sibling helper has its own process guard immediately before writing files.
        if ($Repair -and $details -match 'Codex processes are still running') {
            $message = 'CODEX_RUNTIME_RUNNING: ' + $message
        }
        throw $message
    }
    try { $report = $output | Out-String | ConvertFrom-Json -ErrorAction Stop }
    catch { throw "Bundled runtime helper returned invalid JSON: $($_.Exception.Message)" }
    if ($null -eq $report -or $report.SchemaVersion -ne 1) { throw 'Bundled runtime helper returned an unsupported or empty report.' }
    return $report
}

function Assert-StaticHealth {
    param($Report)
    if ($Report.Package.Version -ne $ExpectedPackageVersion) {
        throw 'The registered AppX version changed during the workflow. Stop and inspect before retrying.'
    }
    $package = Get-AppxPackage -Name OpenAI.Codex -ErrorAction Stop | Sort-Object Version -Descending | Select-Object -First 1
    if ($null -eq $package -or $package.Version.ToString() -ne $ExpectedPackageVersion -or $package.Status.ToString() -ne 'Ok') {
        throw 'The live registered package version/status does not match the expected healthy package.'
    }
    if ($Report.Package.BundledManifestExists -ne $true -or @($Report.Runtime.Files).Count -ne 6) {
        throw 'The AppX bundle report must contain exactly six required runtime files.'
    }
    $names = @($Report.Runtime.Files | ForEach-Object { $_.Name })
    if (@($names | Select-Object -Unique).Count -ne 6 -or
        @(Compare-Object $requiredNames $names).Count -ne 0) {
        throw 'Required runtime files are missing, duplicated, or unsupported.'
    }
    foreach ($row in $Report.Runtime.Files) {
        if ($row.SourceExists -ne $true -or $row.SourceHash -notmatch '^[a-fA-F0-9]{64}$') {
            throw "AppX runtime source is missing or cannot be hashed: $($row.Name)."
        }
        if ($row.Matches -isnot [bool] -or $row.DestinationExists -isnot [bool]) {
            throw 'Runtime report contains unknown file states.'
        }
        $hashMatches = $row.DestinationExists -and $row.DestinationHash -match '^[a-fA-F0-9]{64}$' -and $row.SourceHash -eq $row.DestinationHash
        if ($row.Matches -ne $hashMatches) { throw "Runtime file status contradicts its hashes: $($row.Name)." }
    }
    if ($Report.Runtime.RelocatedRuntimeConfigured -isnot [bool]) { throw 'Runtime configuration state is unknown.' }
    if ($Report.CodexHome.NeedsRepair -ne $false -or $Report.Marketplace.SourceMismatch -ne $false) {
        throw 'A path or marketplace mismatch needs separate authorization; this workflow only synchronizes runtime drift.'
    }
}

function Assert-CodexClosed {
    # Standalone synchronization never stops processes. The authorized update orchestrator
    # may handle one confirmed package-owned desktop relaunch and rerun this gate.
    $active = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
        $_.Name -in @('ChatGPT.exe', 'Codex.exe', 'codex.exe', 'node_repl.exe', 'codex-code-mode-host.exe')
    })
    if ($active.Count -gt 0) { throw 'CODEX_RUNTIME_RUNNING: Codex or its runtime is running. Fully close it and rerun this synchronization from standalone PowerShell.' }
}
try {
    $before = Get-BundledHealth
    if ([string]::IsNullOrWhiteSpace($ExpectedPackageVersion)) { $ExpectedPackageVersion = $before.Package.Version }
    Assert-StaticHealth $before
    $relocated = $before.Runtime.RelocatedRuntimeConfigured
    $needsRepair = $relocated -and @($before.Runtime.Files | Where-Object { -not $_.Matches }).Count -gt 0
    if (-not $Json) { Write-Host "Registered package: $ExpectedPackageVersion; runtime synchronization needed: $needsRepair" }
    if (-not $Apply) {
        if ($Json) {
            [pscustomobject]@{ SchemaVersion = 1; Outcome = 'Preview'; PackageVersion = $ExpectedPackageVersion; RuntimeVerified = $false; RepairNeeded = $needsRepair } | ConvertTo-Json
        }
        else { Write-Host 'Preview only. No files, environment, configuration, or processes were changed. Preview is not startup approval.' }
        return
    }
    Assert-CodexClosed
    if ($needsRepair) {
        $repaired = Get-BundledHealth -Repair
        Assert-StaticHealth $repaired
    }
    # A separate helper process rehashes files; the repair's own summary is insufficient.
    $after = Get-BundledHealth
    Assert-StaticHealth $after
    if ($after.Runtime.RelocatedRuntimeConfigured -ne $relocated) { throw 'The runtime override configuration changed during synchronization.' }
    if ($relocated -and @($after.Runtime.Files | Where-Object { -not $_.Matches }).Count -gt 0) {
        throw 'Runtime hash mismatches remain after synchronization, regardless of the helper recommendation flag.'
    }
    Assert-CodexClosed
    # Pin and recheck live registration after hashing/process checks, not just the report's version.
    Assert-StaticHealth $after
    $result = [pscustomobject]@{
        SchemaVersion = 1
        Outcome = 'Verified'
        PackageVersion = $ExpectedPackageVersion
        PackageStatus = 'Ok'
        RuntimeMode = if ($relocated) { 'Relocated' } else { 'AppX' }
        RuntimeVerified = $true
        VerifiedFileCount = 6
    }
    if ($Json) { $result | ConvertTo-Json }
    else {
        Write-Host 'Pre-start checks passed. No desktop app was launched. Start Codex manually and verify Browser/Chrome in a fresh task.'
        if (-not $relocated) { Write-Host 'AppX runtime sources verified. Unused relocated runtime copies were not enabled or changed.' }
    }
}
catch {
    if (-not $Json) { Write-Host 'PRE-START CHECKS FAILED. Do not start Codex. Preserve this error; do not retry in a loop.' }
    throw
}
