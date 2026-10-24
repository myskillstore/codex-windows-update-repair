param([ValidateSet('', 'Success', 'SameVersion', 'GateExit', 'Empty')][string]$NativeCase = '')

$ErrorActionPreference = 'Stop'
$repairScript = Join-Path $PSScriptRoot 'repair-codex-update.ps1'
$testDependency = Join-Path $PSScriptRoot 'sync-bundled-runtime-before-start.ps1'
$global:updateTestState = $null

# All OS mutations and the child gate are mocked. This suite never closes Desktop.
function Get-AppxPackage {
    $state = $global:updateTestState
    $state.PackageCalls++
    $version = if ($state.Registered) { $state.AfterVersion } else { $state.BeforeVersion }
    if ($state.ChangeFinalPackage -and $state.PackageCalls -ge 3) { $version = '9.0.0.0' }
    [pscustomobject]@{ Name = 'OpenAI.Codex'; Version = [version]$version; Status = $state.Status }
}
function Add-AppxPackage {
    $global:updateTestState.RegisterCalls++
    if ($global:updateTestState.RegisterFailure) { throw 'mock registration failed' }
    $global:updateTestState.Registered = $true
}
function Get-CimInstance {
    [pscustomobject]@{ ProcessId = $PID; Name = 'powershell.exe'; ParentProcessId = 0 }
}
function Get-Process {
    $global:updateTestState.ProcessCalls++
    if ($global:updateTestState.Relaunch -and $global:updateTestState.GateCalls -gt 0) {
        [pscustomobject]@{ Id = 99999; ProcessName = 'ChatGPT'; Path = (Join-Path $env:ProgramFiles 'WindowsApps\OpenAI.Codex_test\app\ChatGPT.exe') }
    }
}
function Stop-Process { throw 'No real or mock process should need termination in these tests.' }
function Start-Sleep { }
function Start-Transcript {
    $global:updateTestState.TranscriptStarts++
    if ($global:updateTestState.LogFailure) { throw 'mock log creation failed' }
}
function Stop-Transcript { $global:updateTestState.TranscriptStops++ }
function powershell.exe {
    $state = $global:updateTestState
    $state.GateCalls++
    $state.GateArguments = @($args)
    $global:LASTEXITCODE = $state.GateExit
    switch ($state.GateKind) {
        'Empty' { return }
        'Malformed' { 'not-json'; return }
        'Throw' { throw 'mock child invocation failed' }
        'Preview' { $state.Result.Outcome = 'Preview' }
        'WrongVersion' { $state.Result.PackageVersion = '9.0.0.0' }
        'Incomplete' { $state.Result.VerifiedFileCount = 5 }
        'NotVerified' { $state.Result.RuntimeVerified = $false }
        'StringTrue' { $state.Result.RuntimeVerified = 'true' }
        'UnknownMode' { $state.Result.RuntimeMode = 'unknown' }
        'BadStatus' { $state.Result.PackageStatus = 'Modified' }
        'BadSchema' { $state.Result.SchemaVersion = 99 }
    }
    $state.Result.PackageVersion = if ($state.GateKind -eq 'WrongVersion') { '9.0.0.0' } else { $state.AfterVersion }
    $state.Result | ConvertTo-Json
}
function Reset-UpdateTest {
    $global:updateTestState = @{
        BeforeVersion = '1.0.0.0'; AfterVersion = '2.0.0.0'; Status = 'Ok'
        Registered = $false; RegisterCalls = 0; RegisterFailure = $false
        PackageCalls = 0; ProcessCalls = 0; GateCalls = 0; GateArguments = @()
        TranscriptStarts = 0; TranscriptStops = 0; LogFailure = $false
        GateExit = 0; GateKind = 'Verified'; Relaunch = $false; ChangeFinalPackage = $false
        Result = @{ SchemaVersion = 1; Outcome = 'Verified'; RuntimeVerified = $true; VerifiedFileCount = 6; RuntimeMode = 'Relocated'; PackageVersion = '2.0.0.0'; PackageStatus = 'Ok' }
    }
}
function Invoke-UpdateCase {
    param([switch]$FailureExpected, [switch]$Preview, [switch]$WhatIf, [switch]$ExplicitFalseSync)
    $output = New-Object 'System.Collections.Generic.List[string]'
    $failed = $false
    $commandArguments = @{ BundledRepairScript = $testDependency; Confirm = $false }
    if (-not $Preview) { $commandArguments.Apply = $true }
    if ($WhatIf) { $commandArguments.WhatIf = $true }
    if ($ExplicitFalseSync) { $commandArguments.SyncBundledRuntime = $false }
    try { & $repairScript @commandArguments 6>&1 | ForEach-Object { $output.Add([string]$_) } }
    catch { $failed = $true }
    if ($failed -ne [bool]$FailureExpected) { throw "Unexpected exit for $($global:updateTestState.GateKind): failure=$failed." }
    $rendered = $output -join "`n"
    if ($FailureExpected -and $rendered -match 'Pre-start checks passed|Codex update verified successfully') { throw 'A failure printed a success/startup message.' }
    if ($global:updateTestState.TranscriptStops -gt 0 -and $global:updateTestState.TranscriptStops -ne 1) { throw 'Transcript cleanup ran unexpectedly.' }
    return $rendered
}

if ($NativeCase) {
    Reset-UpdateTest
    if ($NativeCase -eq 'SameVersion') { $global:updateTestState.AfterVersion = $global:updateTestState.BeforeVersion }
    if ($NativeCase -eq 'GateExit') { $global:updateTestState.GateExit = 7 }
    if ($NativeCase -eq 'Empty') { $global:updateTestState.GateKind = 'Empty' }
    & $repairScript -Apply -Confirm:$false -BundledRepairScript $testDependency
    exit 0
}

Reset-UpdateTest
$preview = Invoke-UpdateCase -Preview
if ($global:updateTestState.RegisterCalls -or $global:updateTestState.GateCalls -or $global:updateTestState.TranscriptStarts) { throw 'Preview changed state.' }
Reset-UpdateTest
$whatIf = Invoke-UpdateCase -WhatIf
if ($global:updateTestState.RegisterCalls -or $global:updateTestState.GateCalls -or $global:updateTestState.TranscriptStarts) { throw 'WhatIf changed state.' }
Reset-UpdateTest
$success = Invoke-UpdateCase
if ($success -notmatch 'Pre-start checks passed' -or $success -notmatch 'Codex update verified successfully') { throw 'Verified upgrade did not report success.' }
if ($global:updateTestState.GateCalls -ne 1 -or $global:updateTestState.TranscriptStops -ne 1) { throw 'Mandatory gate/log cleanup did not run.' }
if ($global:updateTestState.GateArguments -notcontains '-Json' -or $global:updateTestState.GateArguments -notcontains '-Apply') { throw 'Gate was not invoked in verifiable apply mode.' }
Reset-UpdateTest
$sameVersion = $global:updateTestState.BeforeVersion
$global:updateTestState.AfterVersion = $sameVersion
$sameVersionOutput = Invoke-UpdateCase
if ($global:updateTestState.GateCalls -ne 1 -or $sameVersionOutput -notmatch 'Pre-start checks passed' -or $sameVersionOutput -match 'Codex update verified successfully') { throw 'An unchanged package skipped verification or claimed an upgrade.' }
Reset-UpdateTest
$falseSwitchOutput = Invoke-UpdateCase -ExplicitFalseSync
if ($global:updateTestState.GateCalls -ne 1) { throw 'The compatibility switch bypassed the mandatory gate.' }

foreach ($kind in @('Empty', 'Malformed', 'Throw', 'Preview', 'WrongVersion', 'Incomplete', 'NotVerified', 'StringTrue', 'UnknownMode', 'BadStatus', 'BadSchema')) {
    Reset-UpdateTest
    $global:updateTestState.GateKind = $kind
    $null = Invoke-UpdateCase -FailureExpected
    if ($global:updateTestState.TranscriptStops -ne 1) { throw "Failure log was not closed: $kind." }
}
Reset-UpdateTest
$global:updateTestState.GateExit = 7
$null = Invoke-UpdateCase -FailureExpected
Reset-UpdateTest
$global:updateTestState.Status = 'Modified'
$null = Invoke-UpdateCase -FailureExpected
if ($global:updateTestState.GateCalls) { throw 'Unhealthy package reached the runtime gate.' }
Reset-UpdateTest
$global:updateTestState.AfterVersion = '0.9.0.0'
$null = Invoke-UpdateCase -FailureExpected
Reset-UpdateTest
$global:updateTestState.Relaunch = $true
$null = Invoke-UpdateCase -FailureExpected
Reset-UpdateTest
$global:updateTestState.ChangeFinalPackage = $true
$null = Invoke-UpdateCase -FailureExpected
Reset-UpdateTest
$global:updateTestState.RegisterFailure = $true
$null = Invoke-UpdateCase -FailureExpected
if ($global:updateTestState.GateCalls) { throw 'Failed registration reached the runtime gate.' }
Reset-UpdateTest
$global:updateTestState.LogFailure = $true
$null = Invoke-UpdateCase -FailureExpected
if ($global:updateTestState.RegisterCalls) { throw 'Log failure was discovered after deployment.' }

# Verify actual powershell.exe -File exit codes as well as mocked return values.
# Child cases use the same OS mocks; no real deployment/logging/termination occurs.
$nativeShell = Join-Path $PSHOME 'powershell.exe'
foreach ($case in @('Success', 'SameVersion', 'GateExit', 'Empty')) {
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $nativeOutput = & $nativeShell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $PSCommandPath -NativeCase $case 2>&1 | Out-String
        $nativeExit = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $previousPreference }
    if ($case -in @('Success', 'SameVersion')) {
        if ($nativeExit -ne 0 -or $nativeOutput -notmatch 'Pre-start checks passed') { throw "Native success contract failed: $case." }
    }
    else {
        if ($nativeExit -eq 0 -or $nativeOutput -match 'Pre-start checks passed|Codex update verified successfully' -or $nativeOutput -notmatch 'UPDATE NOT VERIFIED') {
            throw "Native failure contract failed: $case."
        }
    }
}
Write-Output 'PASS: 27 orchestration scenarios, including four real PowerShell subprocess exit-code checks with mocked OS mutations.'
