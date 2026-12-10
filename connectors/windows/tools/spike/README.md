# Windowless-run spike (E02.1, #19)

Throw-away tools that measure how a scheduled run can start without a window. **Not part of the connector**: `Install-SyncoraConnector.ps1` never copies `tools/`, and the release ZIP leaves it out. The decision they inform: [docs/decisions/connector-windowless-run.md](../../../../docs/decisions/connector-windowless-run.md).

The probe never records event content or your user name. It writes counts, the names of the properties it could read, session facts and error types to `%LOCALAPPDATA%\Syncora\spike\<candidate>.jsonl`.

| File | What |
|---|---|
| `probe.ps1` | One run: Outlook COM (5 items of the default calendar), a DPAPI round trip, the session facts. Exit 0, 3 (DPAPI failed) or 4 (COM failed). |
| `Register-ProbeTasks.ps1` | Registers the candidates under `\Syncora Spike\` (every 5 minutes for 4 hours); `-Remove` removes them. `baseline` and `conhost` use the same command lines as the connector's `Hidden` and `Conhost` launchers. |
| `Get-ProbeResults.ps1` | One row per candidate, with the task's last result. |

## Run it (about 30 minutes of your attention, spread over an hour)

In a normal (not admin) PowerShell window, in this folder:

```powershell
Unblock-File .\*.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Register-ProbeTasks.ps1 -IncludeS4U -IncludePassword
```

1. Keep Outlook open. Start a screen recording (Win+Alt+R in Xbox Game Bar, or Snipping Tool's video mode) and watch two runs (they start every 5 minutes).
2. Lock the screen (Win+L) for 15 minutes, then unlock.
3. Close Outlook and wait for one more run.
4. Read the results:
   ```powershell
   .\Get-ProbeResults.ps1 | Format-Table -AutoSize
   ```
5. Clean up:
   ```powershell
   .\Register-ProbeTasks.ps1 -Remove
   Remove-Item "$env:LOCALAPPDATA\Syncora\spike" -Recurse
   ```

Post the table, the recordings and any Defender or EDR notification to issue #19.

## What to look for

- **baseline** (`powershell.exe -WindowStyle Hidden`) is expected to flash a window: that is the reference, and the connector's `-Launcher Hidden`.
- **conhost** (`conhost.exe --headless`, the connector's default) must show nothing, no taskbar entry, with `ComOk` and `DpapiOk` equal to `Runs`, unlocked and locked.
- **s4u** is expected to fail COM and DPAPI; **password** to fail COM. If either surprises us, the decision changes.
- `newOutlookDefault`: switch New Outlook on once and see the run's `comError`.
