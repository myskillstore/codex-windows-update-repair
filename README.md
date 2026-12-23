# Codex Windows Update Repair

Codex Windows Update Repair 是一个用于诊断和修复 Windows 上 Codex 桌面版更新卡住问题的开源 Skill，重点处理“点击更新后应用关闭，但版本没有变化”这类 Microsoft Store/MSIX 注册故障。
Codex Windows Update Repair is an open-source skill for diagnosing and repairing stuck Codex desktop updates on Windows, especially Microsoft Store/MSIX registration failures where the app closes but the installed version does not change.

[English README](README.en.md)

当前版本：`v0.3.1`。更新默认执行运行时同步和独立校验，并能处理一次注册成功后的意外重启。

## 为什么需要它

Windows 上的 Codex 桌面版可能同时出现多个互相矛盾的状态：应用内提示有更新，`winget` 却显示没有升级；新包已经下载或暂存，Windows 实际启动的仍是旧版本；点击更新后应用关闭，却因为 Electron 子进程尚未完全退出而导致 AppX 注册失败。

这种问题很难仅凭界面判断。`download_completed` 不代表更新已经生效，`winget` 对 Microsoft Store 产品返回 `Version: Unknown` 时也无法证明当前版本是最新。反复点击更新、直接重置应用或卸载重装，可能中断任务或影响本地状态，却仍然没有解释根因。

这个 Skill 会先建立证据时间线，再区分：

- 正常的更新触发退出；
- Electron/Chromium 主进程崩溃；
- 已下载但尚未注册的 MSIX 包；
- 被残留应用进程阻止的 AppX 注册；
- Store、应用内更新清单与 `winget` 之间的版本不一致。

修复阶段默认只预演。只有用户明确授权后，脚本才会关闭属于 Codex Windows 包的桌面进程，并尝试注册已经暂存的最高版本；它不会自动重置、卸载或删除 Codex 数据。

如果安装配置了复制到包目录之外的运行时，仅注册新版还不够：新版界面可能继续调用旧 CLI，甚至以“无法加载组织设置”弹窗表现出来。更新脚本现在默认执行运行时同步和独立校验，六个文件与当前包匹配、AppX 状态正常且应用仍关闭后才输出 `Pre-start checks passed` 和升级成功提示。任何阶段失败都会返回非零退出码、提示不要启动，并保存执行日志；即使注册版本未变化，也会校验当前版本，但不会称为升级成功。

Windows 也可能在注册成功后立刻重新启动 Codex，导致同步过程被占用的运行时阻止。新版脚本会在已授权的更新中识别并关闭刚注册版本的桌面进程一次，等待退出并继续同步校验；如果是在校验过程中发现重启，则最多重新校验一次。再次重启或出现其他错误时会停止，并将子脚本的原始错误一并写入执行日志。

## 适用范围

适合以下情况：

- Codex 长期显示“有更新”；
- 点击更新后 Codex 关闭，但不会重新启动；
- 手动打开后仍然显示待更新；
- `winget upgrade` 显示没有可用升级，但应用仍提示更新；
- AppX/Store 日志出现 `BlockedOnUser`、`0x80070005` 或“需要关闭 OpenAI.Codex”；
- 需要判断自动退出究竟是崩溃还是更新行为。

不适用于 Codex CLI 的普通升级，也不用于修复其他 Windows 应用。

## 安装

将仓库克隆到 Codex Skills 目录：

```powershell
$skillsRoot = if ($env:CODEX_HOME) {
  Join-Path $env:CODEX_HOME 'skills'
} else {
  Join-Path $env:USERPROFILE '.codex\skills'
}

git clone https://github.com/myskillstore/codex-windows-update-repair.git `
  (Join-Path $skillsRoot 'codex-windows-update-repair')
```

这段命令会在未设置 `CODEX_HOME` 时自动使用默认的 `~/.codex/skills` 目录。

重启 Codex 后，可以显式调用：

```text
使用 $codex-windows-update-repair 检查为什么我的 Windows Codex 更新一直卡住。
```

## 直接运行诊断脚本

只读诊断：

```powershell
.\scripts\diagnose-codex-update.ps1
```

保存经过基础路径脱敏的 JSON 报告：

```powershell
.\scripts\diagnose-codex-update.ps1 -OutputPath .\codex-update-diagnostics.json
```

分享报告前仍应人工检查其中是否包含敏感信息。

## 修复已经暂存但未注册的更新

必须在独立的 Windows Terminal 或 PowerShell 中运行，不能使用 Codex 内置终端。

须同时安装相邻的 `codex-windows-bundled-plugin-repair`。同步校验是默认必经步骤，旧命令中的 `-SyncBundledRuntime` 仍可使用，但省略或设为 false 都不会跳过校验。授权须涵盖更新、关闭一次意外重新启动的新版桌面进程，以及不一致运行时与相关配置/用户环境条目的备份、同步。未启用的重定位运行时不会被自动启用。

先预演：

```powershell
.\scripts\repair-codex-update.ps1
```

确认当前任务已经保存后，再执行：

```powershell
.\scripts\repair-codex-update.ps1 -Apply
```

脚本还会显示一次高影响操作确认。只有退出码为 0、且最后看到 `Pre-start checks passed` 时才能手动启动 Codex。不要把中途的注册版本输出当成全部完成。检查实际注册版本：

```powershell
Get-AppxPackage -Name OpenAI.Codex |
  Select-Object Name, Version, Status
```

执行日志默认保存到 `%LOCALAPPDATA%\OpenAI\Codex\update-repair-logs`，也可通过 `-LogPath <new-log-path>` 指定新文件；预演不写日志。失败时保留日志和失败阶段，不要反复注册。若应用包已经更新，可关闭 Codex 后预演、再执行独立运行时同步：

```powershell
.\scripts\sync-bundled-runtime-before-start.ps1
.\scripts\sync-bundled-runtime-before-start.ps1 -Apply
```

未看到成功标志表示启动前校验未确认，不代表所有文件都未复制。详见 [恢复流程](references/recovery.md)。Browser/Chrome 的实际功能仍须启动后在新会话验收。

## 开发验证

以下回归测试使用模拟包、进程和辅助脚本，不会注册应用、停止真实进程或覆盖运行时：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Test-PreStartRuntimeSync.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Test-UpdateOrchestration.ps1
```

## 安全边界

- 诊断默认只读。
- 修复必须显式使用 `-Apply`，并经过 PowerShell 确认。
- 修复脚本检测到自己运行在 Codex 进程树下时会拒绝执行。
- 不会删除日志、会话、项目或 `<CODEX_HOME>`。
- 不会自动 Reset、卸载或重装应用。
- 注册失败后只报告错误，不会无限重试。

## 项目结构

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

## 许可证

[MIT License](LICENSE)
