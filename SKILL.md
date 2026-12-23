---
name: codex-windows-update-repair
description: Diagnose and repair stuck Windows Codex Desktop updates and perform post-update, pre-start runtime consistency checks. Use for Store/MSIX registration failures or authorized manual updates with relocated runtimes; not ordinary Codex CLI upgrades.
metadata:
  version: "0.3.1"
---

# Codex Windows Update Repair

Diagnose the Windows Codex desktop package before changing it, distinguish update failures from application crashes, and use the least destructive recovery that fits the evidence.

## Required workflow

- Manual update scripts must check and report the current administrator token. When packaged-service registration is known to require elevation, use `-RequireAdministrator` so a non-elevated apply stops before closing Codex. This precheck does not guarantee deployment success or make routine plugin repair require elevation.

- Distinguish packaged-service error `0x80073D28` (possibly wrapped in `0x80073CF6`) from package-in-use errors. When deployment evidence requires administrator privileges for `windows.service`, read the recovery reference and hand off one elevated retry under the same Windows account. Do not self-elevate or infer that app reopening caused the failure.

1. Start read-only. Record the installed `OpenAI.Codex` AppX version, active package processes, recent Codex updater lines, Crashpad report timestamps, and relevant Microsoft Store/AppX deployment events. Prefer `scripts/diagnose-codex-update.ps1` when available.
2. Establish a timeline. Do not call an update-triggered shutdown a crash unless Crashpad or Windows events support that conclusion. Do not treat `winget upgrade` reporting no update as authoritative when the Store product version is `Unknown` or inventory matching fails.
3. Classify the failure before proposing a repair. Common evidence includes a newer package being staged, `RegisterByPackageFamilyName` failing with `0x80070005`, or an event saying the Codex app must be closed.
4. Preserve active work. Before stopping the desktop app or registering a package, tell the user that current Codex tasks will be interrupted and obtain explicit authorization for the mutation.
5. Run repair only from a standalone Windows Terminal or PowerShell process. Never launch the repair from the Codex integrated terminal or an agent shell whose ancestor is Codex; closing the app would terminate the repair itself.
6. Prefer registering the highest already-staged Store package over resetting or uninstalling the app. Use `scripts/repair-codex-update.ps1` in preview mode first, then with `-Apply` only after authorization.
7. Registration alone is not update success. The repair script always runs the pre-start gate, including when the version did not advance (Windows may already have registered it). For configured relocated runtimes, require all six destination SHA-256 hashes to match the current AppX sources in an independent post-repair inspection. Require package status `Ok`, a stable version, and Codex still closed before printing success or recommending startup. An unchanged version can pass current-version verification, but must not be described as an upgrade. Do not loop, reset, or uninstall automatically.
8. Read [references/recovery.md](references/recovery.md) before applying the combined workflow. The sibling bundled-plugin repair helper is required; authorization covers registration, closing a newly registered Codex desktop once if it reopens during the workflow, and backup/synchronization of mismatched configured runtimes and related existing config/user environment entries. `-SyncBundledRuntime` remains accepted and cannot disable the gate. Unused relocated runtimes stay unused. If a relaunch occurs, verify the live package/version, close only its package-owned desktop processes once, and rerun verification if needed without registering again. Never retry unrelated failures or kill standalone CLI processes. On a repeated relaunch or other failure, stop, keep Codex closed, and preserve the transcript, failing phase, and original child error. Missing `Pre-start checks passed` means startup verification is unconfirmed. Do not claim Browser/Chrome works until tested after startup in a fresh task.

If registration succeeded but pre-start verification failed, compare the successful registration event, desktop process creation time, and transcript end. If Windows reopened Codex before synchronization finished, fully exit it and use the standalone `scripts/sync-bundled-runtime-before-start.ps1 -Apply -ExpectedPackageVersion <registered-version>` after authorization and preview. The standalone script never closes processes and must still validate all six files.

If startup shows "Unable to load organization settings" with `policy read failed reason=protocol`, compare the Desktop package with the configured CLI/runtime hashes before attributing the generic dialog to networking. A new package with an old overridden backend can fail policy-protocol negotiation. Do not bypass organization policy or remove runtime overrides as an unverified workaround.

## Scenario references

- Read [references/diagnostics.md](references/diagnostics.md) when interpreting updater logs, Store/AppX events, Crashpad evidence, or version disagreement.
- Read [references/recovery.md](references/recovery.md) before any package registration, Store repair, reset, or reinstall recommendation.

## Safety boundaries

- Diagnosis is read-only unless the user explicitly supplies an output path for a report.
- Package registration requires explicit authorization immediately before execution.
- Never delete Codex sessions, logs, application data, or `<CODEX_HOME>` as part of routine repair.
- Treat Reset and uninstall/reinstall as last-resort user-directed actions and recommend backing up local state first.
- Redact usernames, home paths, SIDs, tokens, and conversation content before sharing diagnostics.
