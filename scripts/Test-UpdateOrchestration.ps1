param([ValidateSet('', 'Success', 'SameVersion', 'GateExit', 'Empty', 'Relaunch')][string]$NativeCase = '')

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
    if ($global:updateTestState.RelaunchOnRegistration) { $global:updateTestState.DesktopRunning = $true }
}
function Get-CimInstance {
    [pscustomobject]@{ ProcessId = $PID; Name = 'powershell.exe'; ParentProcessId = 0 }
}
function Get-Process {
    $state = $global:updateTestState
    $state.ProcessCalls++
    if ($state.DesktopRunning) {
        $version = if ($state.UnexpectedDesktopVersion) { '9.0.0.0' } elseif ($state.Registered) { $state.AfterVersion } else { $state.BeforeVersion }
        $path = Join-Path $env:ProgramFiles "WindowsApps\OpenAI.Codex_$($version)_x64__test\app\ChatGPT.exe"
        [pscustomobject]@{ Id = 99999; ProcessName = 'ChatGPT'; Path = $path }
    }
    if ($state.UnrelatedProcess) {
        [pscustomobject]@{ Id = 88888; ProcessName = 'ChatGPT'; Path = (Join-Path $env:ProgramFiles 'OtherApp\ChatGPT.exe') }
    }
}
function Stop-Process {
    param([int]$Id, [switch]$Force, $ErrorAction)
    if ($Id -ne 99999 -or -not $global:updateTestState.DesktopRunning) { throw 'Attempted to stop an unrelated or missing process.' }
    $global:updateTestState.StopCalls++
    $global:updateTestState.DesktopRunning = $false
}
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
    if ($state.RelaunchAfterGate -and $state.GateCalls -eq 1) { $state.DesktopRunning = $true }
    if (($state.RelaunchDuringGate -and $state.GateCalls -eq 1) -or ($state.RepeatedRelaunch -and $state.GateCalls -eq 2)) {
        $state.DesktopRunning = $true
        $global:LASTEXITCODE = 1
        if ($NativeCase -eq 'Relaunch') {
            # Exercise actual native stderr through the parent's redirected stream.
            & (Join-Path $PSHOME 'powershell.exe') -NoProfile -NonInteractive -Command "throw 'CODEX_RUNTIME_RUNNING: mock desktop reopened during inspection.'"
        }
        else { Write-Error 'CODEX_RUNTIME_RUNNING: mock desktop reopened during inspection.' -ErrorAction Continue }
        return
    }
    if ($state.GateExit -ne 0) {
        if ($state.GenericFailureWithRelaunch) { $state.DesktopRunning = $true }
        if ($NativeCase -eq 'GateExit') {
            & (Join-Path $PSHOME 'powershell.exe') -NoProfile -NonInteractive -Command "throw 'mock child stderr: actual verification failure'"
        }
        else { Write-Error 'mock child stderr: actual verification failure' -ErrorAction Continue }
        return
    }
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
        GateExit = 0; GateKind = 'Verified'; ChangeFinalPackage = $false
        DesktopRunning = $false; StopCalls = 0; RelaunchOnRegistration = $false; RelaunchDuringGate = $false; RelaunchAfterGate = $false
        RepeatedRelaunch = $false; UnexpectedDesktopVersion = $false; UnrelatedProcess = $false; GenericFailureWithRelaunch = $false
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
    if ($NativeCase -eq 'Relaunch') { $global:updateTestState.RelaunchDuringGate = $true }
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
$failureOutput = Invoke-UpdateCase -FailureExpected
if ($failureOutput -notmatch 'mock child stderr: actual verification failure') { throw 'Child error details were lost.' }
Reset-UpdateTest
$global:updateTestState.Status = 'Modified'
$null = Invoke-UpdateCase -FailureExpected
if ($global:updateTestState.GateCalls) { throw 'Unhealthy package reached the runtime gate.' }
Reset-UpdateTest
$global:updateTestState.AfterVersion = '0.9.0.0'
$null = Invoke-UpdateCase -FailureExpected
foreach ($relaunchCase in @('RelaunchOnRegistration', 'RelaunchDuringGate', 'RelaunchAfterGate')) {
    Reset-UpdateTest
    $global:updateTestState[$relaunchCase] = $true
    $global:updateTestState.UnrelatedProcess = $true
    $relaunchOutput = Invoke-UpdateCase
    $expectedGateCalls = if ($relaunchCase -eq 'RelaunchOnRegistration') { 1 } else { 2 }
    if ($global:updateTestState.RegisterCalls -ne 1 -or $global:updateTestState.StopCalls -ne 1 -or
        $global:updateTestState.GateCalls -ne $expectedGateCalls -or $relaunchOutput -notmatch 'Pre-start checks passed') {
        throw "Relaunch recovery did not finish one registration and a verified gate: $relaunchCase."
    }
    if ($relaunchCase -eq 'RelaunchDuringGate' -and $relaunchOutput -notmatch 'mock desktop reopened during inspection') {
        throw 'Recovered child process error was lost.'
    }
}
Reset-UpdateTest
$global:updateTestState.RelaunchDuringGate = $true
$global:updateTestState.RepeatedRelaunch = $true
$null = Invoke-UpdateCase -FailureExpected
if ($global:updateTestState.StopCalls -ne 1 -or $global:updateTestState.GateCalls -ne 2 -or $global:updateTestState.RegisterCalls -ne 1) {
    throw 'Repeated relaunch exceeded the recovery budget.'
}
Reset-UpdateTest
$global:updateTestState.RelaunchOnRegistration = $true
$global:updateTestState.UnexpectedDesktopVersion = $true
$null = Invoke-UpdateCase -FailureExpected
if ($global:updateTestState.StopCalls -or $global:updateTestState.GateCalls) { throw 'An unexpected desktop version was stopped or verified.' }
Reset-UpdateTest
$global:updateTestState.GateExit = 7
$global:updateTestState.GenericFailureWithRelaunch = $true
$null = Invoke-UpdateCase -FailureExpected
if ($global:updateTestState.StopCalls -or $global:updateTestState.GateCalls -ne 1) { throw 'An unrelated gate failure triggered relaunch recovery.' }
Reset-UpdateTest
$global:updateTestState.RelaunchOnRegistration = $true
$global:updateTestState.ChangeFinalPackage = $true
$null = Invoke-UpdateCase -FailureExpected
if ($global:updateTestState.StopCalls -or $global:updateTestState.GateCalls) { throw 'A changed package was stopped or verified during relaunch recovery.' }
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
foreach ($case in @('Success', 'SameVersion', 'GateExit', 'Empty', 'Relaunch')) {
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $nativeOutput = & $nativeShell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $PSCommandPath -NativeCase $case 2>&1 | Out-String
        $nativeExit = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $previousPreference }
    if ($case -in @('Success', 'SameVersion', 'Relaunch')) {
        if ($nativeExit -ne 0 -or $nativeOutput -notmatch 'Pre-start checks passed') { throw "Native success contract failed: $case." }
        if ($case -eq 'Relaunch' -and $nativeOutput -notmatch 'mock desktop reopened during inspection') { throw 'Native relaunch diagnostics missing.' }
    }
    else {
        if ($nativeExit -eq 0 -or $nativeOutput -match 'Pre-start checks passed|Codex update verified successfully' -or $nativeOutput -notmatch 'UPDATE NOT VERIFIED') {
            throw "Native failure contract failed: $case."
        }
        if ($case -eq 'GateExit' -and $nativeOutput -notmatch 'mock child stderr: actual verification failure') { throw 'Native child stderr was lost.' }
    }
}
Write-Output 'PASS: 34 orchestration scenarios, including five real PowerShell subprocess exit-code checks with mocked OS mutations.'
