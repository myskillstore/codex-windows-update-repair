# Recovery procedure

Read this reference before changing package registration or recommending Store reset/reinstallation.

## Recovery order

1. Finish or pause active Codex tasks.
2. Preview the repair from a standalone PowerShell or Windows Terminal:

   ```powershell
   .\scripts\repair-codex-update.ps1
   ```

3. Review the installed version and the package processes that would be stopped.
4. After explicit authorization, apply the repair:

   ```powershell
   .\scripts\repair-codex-update.ps1 -Apply
   ```

5. Verify with:

   ```powershell
   Get-AppxPackage -Name OpenAI.Codex |
     Select-Object Name, Version, Status
   ```

6. Start Codex manually only after `Pre-start checks passed` and a zero exit code. The final success message appears after runtime verification, not after package registration alone. Then check whether another rollout version is offered.

## What the repair does

### Required pre-start verification

Install `codex-windows-bundled-plugin-repair` beside this skill. Preview and apply the combined workflow:

```powershell
.\scripts\repair-codex-update.ps1
.\scripts\repair-codex-update.ps1 -Apply
```

Use `-BundledRepairScript "<bundled-skill>\scripts\Repair-CodexBundledPlugins.ps1"` if the skills are not siblings. A missing dependency aborts before package registration. The apply confirmation includes backup and synchronization of runtime files and related configuration/user environment entries; obtain explicit authorization for that full scope.

The gate is mandatory even without `-SyncBundledRuntime`; the old switch is accepted for compatibility. Before stopping Codex, apply creates an execution transcript under `%LOCALAPPDATA%\OpenAI\Codex\update-repair-logs`. Use `-LogPath <new-log-path>` to select another location. Preview creates no log. If logging cannot start, deployment does not begin. Logs can contain local paths; redact before sharing.

After registration, the script inspects without launching Codex CLI or Desktop, synchronizes mismatches when relocated runtimes are already configured, then starts a separate inspection that rehashes every required file. This also runs when the registered version is unchanged, so a previously registered update with an old backend can be recovered without another version advance. That outcome is reported as current-version verification, not a new upgrade. An unused relocated runtime stays unused.

The gate requires the complete six-file set, valid source SHA-256 hashes, and (when relocated runtimes are configured) matching destination hashes. It does not accept `RepairRecommended = false` as a substitute for file verification. It checks the live registered AppX version/status as well as the report, and rejects version changes, path mismatches, incomplete/invalid JSON, nonzero helper exit codes, remaining hash mismatches, or a Codex relaunch. The parent accepts only a structured `Outcome = Verified` result, then rechecks the package and desktop processes before printing `Pre-start checks passed` and permitting manual startup.

Failure prints `UPDATE NOT VERIFIED` with the phase and transcript location and exits nonzero. Keep Codex closed and preserve the error/log. Package registration may already have succeeded; repair that current version with the standalone gate below instead of forcing registration repeatedly. Do not interpret an absent success marker as proof that no files were copied. Keep backups from the bundled helper.

For a Store/manual update already completed, fully close Codex and use the standalone gate (preview first, apply only after runtime/config/environment authorization):

```powershell
.\scripts\sync-bundled-runtime-before-start.ps1
.\scripts\sync-bundled-runtime-before-start.ps1 -Apply
```

This standalone command does not require a further version advance. With `-Json`, it emits one machine-readable result (`Outcome = Preview` or `Verified`) and no success banner; a preview never approves startup. Existing materialized plugin caches may remain old until startup; actual Browser/Chrome and fresh-task capability checks still happen after reopening.

### Organization-settings dialog after an update

The generic "Unable to load organization settings" dialog may mention networking even when the startup log says `policy read failed reason=protocol`. Compare the AppX package with the CLI selected by `CODEX_CLI_PATH` and the six runtime hashes. A registered new Desktop with an old overridden CLI/backend can fail policy negotiation. Close Codex and use the standalone pre-start workflow after authorization; verify hashes and fresh startup logs. This does not authorize disabling organization policy, deleting config, changing proxies, or removing runtime overrides. Without the original update transcript, report a missed gate as unconfirmed rather than inventing its cause.

The script stops only `ChatGPT.exe` processes whose executable path belongs to the `OpenAI.Codex_*` WindowsApps package. It then asks Windows to register the highest staged package for the current user by package family name.

The script does not remove the existing package, reset application data, delete `<CODEX_HOME>`, or start Codex automatically.

## Failure handling

- The repair helper reports whether its current token is elevated. For a known packaged-service elevation requirement, run the preview with `-RequireAdministrator -SyncBundledRuntime`, then authorize `-Apply -RequireAdministrator -SyncBundledRuntime` in a standalone elevated terminal under the same Windows account. The required-token check runs before process shutdown and registration. It does not automatically discover every staged manifest requirement, self-elevate, or guarantee that other deployment errors cannot occur.

- If the detailed deployment error is `0x80073D28` and says administrator privileges are required to install a packaged service (`windows.service`), request one user-authorized retry from a standalone terminal opened as Administrator under the same Windows account. A wrapper error `0x80073CF6` alone is insufficient for this classification. Do not automatically elevate or run as a different administrator account: package registration and user environment synchronization are user-specific. Retain the apply confirmation and pre-start runtime gate. If termination succeeded before this error, app reopening is not evidence that running processes caused this attempt to fail. Stop if the elevated retry fails and preserve its detailed deployment error.

- If the script detects that it is running under Codex, it stops before changing anything. Re-run it from a standalone terminal.
- If package registration still reports that Codex must close, use Task Manager to confirm no package-owned `ChatGPT.exe` remains, then make one more user-authorized attempt.
- If registration returns Access Denied without a package-in-use message, retry once from a standalone PowerShell opened as Administrator.
- If no higher staged version exists, complete one current-version runtime verification and report that no upgrade was observed. If an update is still expected, open Microsoft Store, visit the Codex/ChatGPT product page, and request it there; do not loop registration.
- If Store remains inconsistent, use Windows Settings > Apps > Installed apps > Codex > Advanced options > Terminate, then Repair. Recheck before considering Reset.
- Reset or uninstall/reinstall only when the user explicitly chooses it after backing up local state. These actions are not part of the routine script.

## Stopping condition

Stop after one normal registration attempt and, when justified, one elevated retry. Report the exact error and preserve the existing package and data rather than repeatedly forcing installation.
