$ErrorActionPreference = 'Stop'
$gate = Join-Path $PSScriptRoot 'sync-bundled-runtime-before-start.ps1'
$global:syncTestState = $null

# No test deploys a package, stops a real process, or writes runtime/configuration files.
function powershell.exe {
    $global:LASTEXITCODE = 0
    $state = $global:syncTestState
    $state.Calls++
    if ($state.HelperFailureAt -eq $state.Calls) {
        $global:LASTEXITCODE = 7
        if ($state.HelperFailureDetails) {
            Write-Error $state.HelperFailureDetails -ErrorAction Continue
        }
        return
    }
    if ($state.EmptyAt -eq $state.Calls) { return }
    if ($state.MalformedAt -eq $state.Calls) { 'not-json'; return }
    if ($args -contains '-RepairRuntimeDrift') {
        $state.Repairs++
        if (-not $state.LeaveDrift) {
            foreach ($row in $state.Report.Runtime.Files) {
                $row.DestinationHash = $row.SourceHash
                $row.DestinationExists = $true
                $row.Matches = $true
            }
            $state.Report.Runtime.DriftDetected = $false
            $state.Report.Runtime.RepairRecommended = $false
        }
    }
    if ($state.ChangeVersionAt -eq $state.Calls) { $state.Report.Package.Version = '9.0.0.0' }
    if ($state.DropFileAt -eq $state.Calls) { $state.Report.Runtime.Files = @($state.Report.Runtime.Files | Select-Object -First 5) }
    $state.Report | ConvertTo-Json -Depth 8
}
function Get-CimInstance {
    $global:syncTestState.ProcessChecks++
    if ($global:syncTestState.Relaunch -and $global:syncTestState.ProcessChecks -gt 1) {
        [pscustomobject]@{ Name = 'ChatGPT.exe' }
    }
    $global:syncTestState.Processes
}
function Get-AppxPackage {
    $global:syncTestState.PackageChecks++
    $version = $global:syncTestState.LiveVersion
    if ($global:syncTestState.ChangeLiveVersion -and $global:syncTestState.PackageChecks -gt 1) { $version = '9.0.0.0' }
    [pscustomobject]@{ Version = [version]$version; Status = $global:syncTestState.LiveStatus }
}
function Reset-TestState {
    $files = @('codex.exe', 'codex-code-mode-host.exe', 'node.exe', 'node_repl.exe', 'codex-command-runner.exe', 'codex-windows-sandbox-setup.exe') | ForEach-Object {
        @{ Name = $_; SourceExists = $true; DestinationExists = $true; Matches = $true; SourceHash = ('a' * 64); DestinationHash = ('a' * 64) }
    }
    $global:syncTestState = @{
        Calls = 0; Repairs = 0; ProcessChecks = 0; PackageChecks = 0
        Processes = @(); LiveVersion = '1.2.3.0'; LiveStatus = 'Ok'; ChangeLiveVersion = $false
        HelperFailureAt = 0; HelperFailureDetails = ''; EmptyAt = 0; MalformedAt = 0; LeaveDrift = $false
        ChangeVersionAt = 0; DropFileAt = 0; Relaunch = $false
        Report = @{
            SchemaVersion = 1
            Package = @{ Version = '1.2.3.0'; BundledManifestExists = $true }
            CodexHome = @{ NeedsRepair = $false }
            Marketplace = @{ SourceMismatch = $false }
            Runtime = @{ DriftDetected = $false; RepairRecommended = $false; RelocatedRuntimeConfigured = $true; Files = @($files) }
        }
    }
}
function Set-TestDrift {
    $row = $global:syncTestState.Report.Runtime.Files[0]
    $row.DestinationHash = 'b' * 64
    $row.Matches = $false
    $global:syncTestState.Report.Runtime.DriftDetected = $true
    $global:syncTestState.Report.Runtime.RepairRecommended = $true
}
function Invoke-TestGate { & $gate @args -Json -BundledRepairScript $gate -ExpectedPackageVersion '1.2.3.0' }
function Expect-Failure {
    param([string]$Case, [scriptblock]$Action, [int]$ExpectedRepairs = 0, [string]$ExpectedError)
    $failed = $false
    $output = New-Object 'System.Collections.Generic.List[string]'
    try { & $Action 6>&1 | ForEach-Object { $output.Add([string]$_) } }
    catch {
        $failed = $true
        if ($ExpectedError -and $_.Exception.Message -notmatch $ExpectedError) {
            throw "Missing expected error detail for $($Case): $($_.Exception.Message)"
        }
    }
    if (-not $failed) { throw "Expected failure: $Case." }
    if (($output -join "`n") -match 'Pre-start checks passed|"Outcome"\s*:\s*"Verified"') { throw "False success: $Case." }
    if ($global:syncTestState.Repairs -ne $ExpectedRepairs) { throw "Unexpected mutation count: $Case." }
}
function Assert-Verified {
    param($Result)
    $resultObject = $Result | Out-String | ConvertFrom-Json
    if ($resultObject.Outcome -ne 'Verified' -or $resultObject.RuntimeVerified -ne $true -or $resultObject.VerifiedFileCount -ne 6) { throw 'Missing verified result.' }
}

Reset-TestState
Set-TestDrift
$preview = Invoke-TestGate | Out-String | ConvertFrom-Json
if ($global:syncTestState.Repairs -ne 0 -or $preview.Outcome -ne 'Preview' -or $preview.RuntimeVerified) { throw 'Preview mutated or approved startup.' }
Reset-TestState
Assert-Verified (Invoke-TestGate -Apply)
if ($global:syncTestState.Calls -ne 2) { throw 'Healthy state was not independently verified.' }
Reset-TestState
Set-TestDrift
Assert-Verified (Invoke-TestGate -Apply)
if ($global:syncTestState.Repairs -ne 1 -or $global:syncTestState.Calls -ne 3) { throw 'Repair/rehash ordering failed.' }
# Even a false-negative recommendation must not skip an actual mismatch.
Reset-TestState
Set-TestDrift
$global:syncTestState.Report.Runtime.RepairRecommended = $false
Assert-Verified (Invoke-TestGate -Apply)
if ($global:syncTestState.Repairs -ne 1) { throw 'A summary flag hid a real mismatch.' }
Reset-TestState
Set-TestDrift
$global:syncTestState.Report.Runtime.RelocatedRuntimeConfigured = $false
$unused = Invoke-TestGate -Apply | Out-String | ConvertFrom-Json
if ($global:syncTestState.Repairs -ne 0 -or $unused.RuntimeMode -ne 'AppX') { throw 'Unused relocated runtime was enabled.' }

Reset-TestState
$global:syncTestState.Report.Package.Version = '9.0.0.0'
Expect-Failure 'wrong version' { Invoke-TestGate -Apply }
Reset-TestState
$global:syncTestState.Report.Runtime.Files[0].SourceExists = $false
Expect-Failure 'missing source' { Invoke-TestGate -Apply }
Reset-TestState
$global:syncTestState.Report.Runtime.Files = @($global:syncTestState.Report.Runtime.Files | Select-Object -First 5)
Expect-Failure 'incomplete file list' { Invoke-TestGate -Apply }
Reset-TestState
$global:syncTestState.Report.Runtime.Files[1].Name = 'codex.exe'
Expect-Failure 'duplicate file' { Invoke-TestGate -Apply }
Reset-TestState
$global:syncTestState.Report.Runtime.Files[0].DestinationHash = 'b' * 64
Expect-Failure 'lying match flag' { Invoke-TestGate -Apply }
Reset-TestState
$global:syncTestState.Report.Runtime.Files[0].SourceHash = 'invalid'
Expect-Failure 'invalid source hash' { Invoke-TestGate -Apply }
Reset-TestState
$global:syncTestState.Report.CodexHome.NeedsRepair = $true
Expect-Failure 'path mismatch' { Invoke-TestGate -Apply }
Reset-TestState
$global:syncTestState.Processes = @([pscustomobject]@{ Name = 'codex.exe' })
Expect-Failure 'running process' { Invoke-TestGate -Apply } -ExpectedError 'CODEX_RUNTIME_RUNNING:'
Reset-TestState
$global:syncTestState.LiveStatus = 'Modified'
Expect-Failure 'bad AppX status' { Invoke-TestGate -Apply }
Reset-TestState
$global:syncTestState.ChangeLiveVersion = $true
Expect-Failure 'live package changed' { Invoke-TestGate -Apply }
Reset-TestState
$global:syncTestState.Relaunch = $true
Expect-Failure 'app relaunched' { Invoke-TestGate -Apply } -ExpectedError 'CODEX_RUNTIME_RUNNING:'
Reset-TestState
$global:syncTestState.HelperFailureAt = 1
Expect-Failure 'initial helper exit' { Invoke-TestGate -Apply }
Reset-TestState
Set-TestDrift
$global:syncTestState.HelperFailureAt = 2
Expect-Failure 'repair helper exit' { Invoke-TestGate -Apply }
Reset-TestState
Set-TestDrift
$global:syncTestState.HelperFailureAt = 2
$global:syncTestState.HelperFailureDetails = 'Codex processes are still running. Fully exit Codex, then run -RepairRuntimeDrift from PowerShell.'
Expect-Failure 'helper detects relaunch before copy' { Invoke-TestGate -Apply } -ExpectedError '(?s)CODEX_RUNTIME_RUNNING:.*Codex processes are still running'
Reset-TestState
Set-TestDrift
$global:syncTestState.HelperFailureAt = 2
$global:syncTestState.HelperFailureDetails = 'Mock copy access error'
Expect-Failure 'helper stderr preserved' { Invoke-TestGate -Apply } -ExpectedError 'Mock copy access error'
Reset-TestState
$global:syncTestState.MalformedAt = 1
Expect-Failure 'invalid helper JSON' { Invoke-TestGate -Apply }
Reset-TestState
$global:syncTestState.EmptyAt = 1
Expect-Failure 'empty helper JSON' { Invoke-TestGate -Apply }
Reset-TestState
$global:syncTestState.HelperFailureAt = 2
Expect-Failure 'independent inspection exit' { Invoke-TestGate -Apply }
Reset-TestState
Set-TestDrift
$global:syncTestState.LeaveDrift = $true
$global:syncTestState.Report.Runtime.RepairRecommended = $false
Expect-Failure 'mismatch after alleged repair' { Invoke-TestGate -Apply } -ExpectedRepairs 1
Reset-TestState
Set-TestDrift
$global:syncTestState.ChangeVersionAt = 3
Expect-Failure 'version change at final inspection' { Invoke-TestGate -Apply } -ExpectedRepairs 1
Reset-TestState
$global:syncTestState.DropFileAt = 2
Expect-Failure 'missing file in final inspection' { Invoke-TestGate -Apply }
Reset-TestState
$global:syncTestState.Report.SchemaVersion = 99
Expect-Failure 'unsupported helper schema' { Invoke-TestGate -Apply }
Reset-TestState
Set-TestDrift
$global:syncTestState.EmptyAt = 3
Expect-Failure 'empty final inspection after repair' { Invoke-TestGate -Apply } -ExpectedRepairs 1

Write-Output 'PASS: 28 pre-start scenarios; preview, repair, independent rehash, hash/schema failures, nonzero exits, relaunch, detailed errors, and package changes.'
