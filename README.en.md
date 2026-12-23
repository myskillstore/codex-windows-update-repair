# Codex Windows Update Repair

Codex Windows Update Repair 是一个用于诊断和修复 Windows 上 Codex 桌面版更新卡住问题的开源 Skill，重点处理“点击更新后应用关闭，但版本没有变化”这类 Microsoft Store/MSIX 注册故障。
Codex Windows Update Repair is an open-source skill for diagnosing and repairing stuck Codex desktop updates on Windows, especially Microsoft Store/MSIX registration failures where the app closes but the installed version does not change.

[中文说明](README.md)

Current version: `v0.3.1`. Runtime synchronization and independent verification are mandatory before reporting update success. The repair can also recover from one unexpected desktop relaunch after registration.

## Why this exists

The Codex desktop app on Windows can expose several conflicting states at once: the app reports an update while `winget` reports none; a newer package is downloaded or staged while Windows still launches the old version; or pressing Update closes the app but AppX registration starts before the Electron processes have fully exited.

The UI alone cannot reliably distinguish these cases. `download_completed` does not prove that the new package is active, and a Microsoft Store product reported as `Version: Unknown` gives `winget` no useful version to compare. Repeatedly pressing Update, resetting the app, or reinstalling may interrupt work or affect local state without establishing the cause.

This skill builds an evidence timeline first, then distinguishes among:

- an expected update-triggered shutdown;
- an Electron/Chromium browser-process crash;
- an MSIX package that was downloaded but not registered;
- AppX registration blocked by a lingering package process;
- version disagreement between Store, the in-app update manifest, and `winget`.

Repair is preview-only by default. After explicit user authorization, the script stops only desktop processes owned by the Codex Windows package and asks Windows to register the highest staged version. It does not reset, uninstall, or delete Codex data.

When runtime overrides select copies outside the package, registration alone can leave a new Desktop calling an old CLI/backend, sometimes causing an "Unable to load organization settings" dialog. The repair now always synchronizes configured relocated runtimes and runs an independent verification before reporting success. All six files must match, the AppX package must remain healthy, and Desktop must remain closed. Failure returns a nonzero exit code, identifies the failed phase, saves a transcript, and tells the user not to start Codex. An unchanged version is still verified but is not reported as a new upgrade.

Windows may also reopen Codex immediately after registration, blocking synchronization of the in-use runtime. During an authorized update, the repair can close the newly registered desktop once, wait for shutdown and continue verification. If it detects a relaunch during verification, it can rerun the gate once. Another relaunch or unrelated failure stops the workflow and retains the child's original error details in the transcript.

## When to use it

Use it when:

- Codex keeps showing an available update;
- pressing Update closes Codex but the app does not relaunch;
- reopening Codex still shows the update;
- `winget upgrade` reports no applicable upgrade while the app reports one;
- AppX/Store logs contain `BlockedOnUser`, `0x80070005`, or a request to close `OpenAI.Codex`;
- you need to determine whether an unexplained exit was a crash or update behavior.

Do not use it for ordinary Codex CLI upgrades or unrelated Windows applications.

## Installation

Clone the repository into the Codex Skills directory:

```powershell
$skillsRoot = if ($env:CODEX_HOME) {
  Join-Path $env:CODEX_HOME 'skills'
} else {
  Join-Path $env:USERPROFILE '.codex\skills'
}

git clone https://github.com/myskillstore/codex-windows-update-repair.git `
  (Join-Path $skillsRoot 'codex-windows-update-repair')
```

When `CODEX_HOME` is unset, this command automatically falls back to the default `~/.codex/skills` directory.

Restart Codex, then invoke the skill explicitly:

```text
Use $codex-windows-update-repair to diagnose why my Codex Windows update is stuck.
```

## Run the diagnostic directly

Read-only diagnostics:

```powershell
.\scripts\diagnose-codex-update.ps1
```

Write a JSON report with basic local-path redaction:

```powershell
.\scripts\diagnose-codex-update.ps1 -OutputPath .\codex-update-diagnostics.json
```

Review the report for sensitive information before sharing it.

## Repair a staged but unregistered update

Run this from a standalone Windows Terminal or PowerShell window, never from the Codex integrated terminal.

Install the sibling `codex-windows-bundled-plugin-repair` skill. Verification is mandatory: the compatibility switch `-SyncBundledRuntime` is still accepted, but omitting it or setting it to false cannot bypass the gate. Authorization covers registration, closing the newly registered desktop once if it unexpectedly reopens, and backup/synchronization of mismatched runtimes and related existing config/user-environment entries. Unused relocated runtimes are not enabled.

Preview first:

```powershell
.\scripts\repair-codex-update.ps1
```

After saving active work, apply the repair:

```powershell
.\scripts\repair-codex-update.ps1 -Apply
```

The script presents another high-impact confirmation. Start Codex manually only after exit code 0 and the final `Pre-start checks passed` marker. An intermediate registered-version message does not mean the workflow is complete. Verify the registered version:

```powershell
Get-AppxPackage -Name OpenAI.Codex |
  Select-Object Name, Version, Status
```

Apply saves a transcript under `%LOCALAPPDATA%\OpenAI\Codex\update-repair-logs`; use `-LogPath <new-log-path>` for another new file. Preview writes no log. On failure, retain the log and failed phase rather than repeatedly registering the package. If the app package has already updated, close Codex, preview, then apply standalone runtime synchronization:

```powershell
.\scripts\sync-bundled-runtime-before-start.ps1
.\scripts\sync-bundled-runtime-before-start.ps1 -Apply
```

A missing success marker means startup verification is unconfirmed, not that no files were copied. See [recovery](references/recovery.md). Actual Browser/Chrome control still requires a fresh-task test after startup.

## Development checks

These regressions mock packages, processes, and helpers. They do not register an app, stop real processes, or overwrite runtime files:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Test-PreStartRuntimeSync.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Test-UpdateOrchestration.ps1
```

## Safety boundaries

- Diagnostics are read-only by default.
- Repair requires `-Apply` and PowerShell confirmation.
- The repair refuses to run when its process tree is owned by Codex.
- It does not delete logs, sessions, projects, or `<CODEX_HOME>`.
- It does not automatically reset, uninstall, or reinstall the app.
- It reports registration failure instead of retrying indefinitely.

## Repository layout

```text
SKILL.md
agents/openai.yaml
references/diagnostics.md
references/recovery.md
scripts/diagnose-codex-update.ps1
scripts/repair-codex-update.ps1
scripts/sync-bundled-runtime-before-start.ps1
scripts/Test-PreStartRuntimeSync.ps1
scripts/Test-UpdateOrchestration.ps1
README.md
README.en.md
```

## License

[MIT License](LICENSE)
