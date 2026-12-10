# Decision: how a scheduled connector run starts without a window

- **Issue:** #19 (E02.1), epic #18. Implemented by #26 (E02.8, `connectors/windows/Install-SyncoraConnector.ps1`).
- **Status:** Accepted, on known Windows behaviour. The measurements on the owner's Windows 11 machine (the table at the end) confirm it or switch the default to the fallback. The probe kit is in [`connectors/windows/tools/spike/`](../../connectors/windows/tools/spike/README.md).
- **Owner decisions (2026-12-08):** a small signed launcher is approved as the fallback if no inbox option runs without a window.

## The requirement

A scheduled run must never show or flash a window, with the screen unlocked or locked. It must still reach Classic Outlook over COM and decrypt the user's token (DPAPI, CurrentUser).

## Candidates

| # | Start method | Window | Outlook COM | DPAPI token | Verdict |
|---|---|---|---|---|---|
| 1 | `powershell.exe -WindowStyle Hidden -File ...` | **Flashes.** Windows creates the console before PowerShell reads the flag. With Windows Terminal as the default terminal, a terminal window can open instead. | Works (user's session) | Works | Rejected as the default; kept as `-Launcher Hidden` for machines where candidate 2 is blocked |
| 2 | `conhost.exe --headless powershell.exe -NonInteractive -File ...`, task "Run only when user is logged on" | **None.** conhost creates the console session without a window and PowerShell inherits it. Bypasses the default-terminal setting because conhost is started explicitly. | Works (user's session, same as Outlook) | Works | **Chosen** (`-Launcher Conhost`, the default) |
| 3a | "Run whether user is logged on or not", **Do not store password** (S4U) | None (non-interactive session) | **Unsupported.** Runs outside the user's desktop session; cannot attach to the running Outlook, and Office automation from a non-interactive session is not supported by Microsoft | **Fails.** S4U has no password, so the user's DPAPI master key is not available | Rejected |
| 3b | "Run whether user is logged on or not", password stored | None | **Unsupported** (same as 3a) | Works | Rejected: Outlook |
| 4 | Signed GUI-subsystem launcher (`SyncoraLauncher.exe`, starts PowerShell with `CreateNoWindow`) | None | Works | Works | **Fallback** (owner approved; not built yet, see below) |

Why not a VBScript/`wscript` wrapper: VBScript is deprecated and being removed from Windows (VISION section 5). The task's own **Hidden** flag only hides the task in the Task Scheduler list; it is not a window mechanism, so the task is left visible.

## Chosen approach

Task `\Syncora\Connector Sync`, registered by `Install-SyncoraConnector.ps1` for the current user, without administrator rights:

```text
Program:           C:\Windows\System32\conhost.exe
Arguments:         --headless "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Users\<user>\AppData\Local\Syncora\Connector\current\Invoke-SyncoraSync.ps1" -NonInteractive
Start in:          C:\Users\<user>\AppData\Local\Syncora\Connector\current
```

The installer writes the full, expanded paths (`%SystemRoot%` and `%LOCALAPPDATA%` of the user), each quoted.

- **`current`** is a directory junction to the installed version's folder (`%LOCALAPPDATA%\Syncora\Connector\<version>`). A junction needs no administrator rights. An upgrade copies the new version beside the old one and moves the junction; the installer also rewrites the task, so its definition always matches the installed version.
- **`-ExecutionPolicy Bypass`** applies to this process only; the machine's or user's policy is never changed.
- **`-NonInteractive` twice:** the first makes PowerShell fail instead of prompting; the second is the connector's own switch, which makes it never ask for a token. The connector cannot see the host's flag, and under `conhost --headless` the session is still interactive, so without its switch a run with no token would try to prompt. With it, a scheduled run with no valid token writes `state: token_required` to `status.json` and exits 3.
- **Principal:** the current user, **Run only when user is logged on** (`LogonType Interactive`), run level **Limited** (never elevated). A locked screen still counts as logged on.
- **Triggers:** at log on of this user, delayed 2 minutes; and once at install time + 2 minutes, repeated every `-IntervalMinutes` (default 60, at least 15) with no end.
- **Settings:** do not start a new instance while one runs (`IgnoreNew`), stop after 15 minutes (`ExecutionTimeLimit PT15M`), run as soon as possible after a missed start (`StartWhenAvailable`), start and keep running on battery (`AllowStartIfOnBatteries`, `DontStopIfGoingOnBatteries`), not hidden.
- **Last Run Result** is the connector's exit code (0-8, `connectors/windows/README.md`, "Exit codes"): conhost and PowerShell pass it through. Any other value is a Windows or Task Scheduler code; `Get-SyncoraStatus.ps1` explains the common ones.

### Outlook COM constraints (for E02.4)

- The run must be in the user's interactive session (candidate 2): that is where Outlook runs, and Microsoft does not support Office automation from a service or a non-interactive session.
- Outlook not running: `New-Object -ComObject Outlook.Application` starts Outlook in the background without UI if the profile opens without a prompt. A profile that asks for a password or a profile choice makes the run fail with `NO_PROFILE` (exit 4). The connector never quits Outlook.
- Object Model Guard: the connector reads only Subject, Location, Start/End (UTC and local), AllDayEvent, BusyStatus, Sensitivity, IsRecurring, GlobalAppointmentID (or EntryID), Categories and the time zones. None of these is guarded, so no security prompt appears even without valid antivirus status. Recipients, organizer, body and attachments are never read.
- New Outlook has no COM. The connector detects `UseNewOutlook = 1` (`HKCU\Software\Microsoft\Office\16.0\Outlook\Preferences`) or a missing `Outlook.Application` class and exits 4 with `NEW_OUTLOOK` / `OUTLOOK_NOT_INSTALLED`.

## Limits and risks

- `conhost.exe --headless` is undocumented. It exists on Windows 10 1809+ and Windows 11. If a future Windows removes it, the task fails with a Last Run Result that is not one of the connector's codes; `Get-SyncoraStatus.ps1` shows it as a Windows code. Reinstall with another launcher (below).
- Some endpoint protection (EDR) rules flag `conhost --headless` because malware uses it too. On such a machine, install with `-Launcher Hidden` today (it flashes a console window briefly at each run), or with the signed launcher once it exists.
- The task runs only while the user is signed in. That is when Outlook has fresh data anyway; a missed start runs at the next opportunity.

## Launchers in the installer

`Install-SyncoraConnector.ps1 -Launcher <name>`; re-running the installer with another launcher rewrites the task.

| Launcher | Program | Arguments | Window |
|---|---|---|---|
| `Conhost` (default) | `%SystemRoot%\System32\conhost.exe` | `--headless "<powershell.exe>" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "<current>\Invoke-SyncoraSync.ps1" -NonInteractive` | None |
| `Hidden` | `%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe` | `-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "<current>\Invoke-SyncoraSync.ps1" -NonInteractive` | **Flashes** a console window at each run. Only for machines where `conhost --headless` is blocked. |
| `Signed` | `<current>\SyncoraLauncher.exe` | `-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "<current>\Invoke-SyncoraSync.ps1" -NonInteractive` (passed to PowerShell) | None. **Not built yet.** |

### How `Signed` will be added

Only if the measurements show a window or an EDR alert for `Conhost` on the owner's machine, or a user needs it:

- About 40 lines of C# (`WinExe` subsystem, .NET Framework 4.8, inbox on Windows 10 and 11, so nothing to install): starts `%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe` with the arguments it was given, `CreateNoWindow = true` and `UseShellExecute = false`, waits and returns PowerShell's exit code, so the task's Last Run Result stays the connector's code. No other logic: it reads no file and no configuration.
- Built in CI with the .NET SDK, Authenticode-signed with the owner's code-signing certificate (a CI secret) and timestamped, shipped in the release ZIP beside the scripts, so `current\SyncoraLauncher.exe` follows upgrades like the scripts do.
- The installer gains `Signed` in its `-Launcher` set: it checks the file's Authenticode signature (`Get-AuthenticodeSignature` is `Valid` and the signer is the expected certificate) before registering the task, and refuses otherwise. The task definition builder (`Get-SyncoraTaskDefinition`, `lib/Install.ps1`) gains one branch; the tests assert its program and arguments as they do for the other two.

## Measurements on the owner's machine (to fill in)

Run the probe kit ([`connectors/windows/tools/spike/README.md`](../../connectors/windows/tools/spike/README.md)) and paste `Get-ProbeResults.ps1` output here with the screen recordings. Then install the connector itself and check that its scheduled runs (the `Conhost` command line above) show no window, unlocked and locked (#26).

| Candidate | Window, unlocked | Window, locked | Taskbar entry | COM ok | DPAPI ok | Defender/EDR alert | Last Run Result |
|---|---|---|---|---|---|---|---|
| baseline (Hidden) | | | | | | | |
| conhost | | | | | | | |
| s4u | | | | | | | |
| password | | | | | | | |
