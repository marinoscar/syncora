# Syncora Windows connector

The Windows PowerShell connector reads selected events from Classic Outlook Desktop, applies the privacy policy on this machine and submits a bounded snapshot to a Syncora server (epic E02, #18). It runs on Windows PowerShell 5.1 (inbox) and PowerShell 7, with no third-party module at run time.

**Status: foundation only (E02.3, #21).** The entry point loads and validates the configuration, logs, records its status and guards against a second run. It does not read Outlook or contact the server yet; later issues of the epic add that. The user guide (install, schedule, token) comes with E02.9.

## Files

| Path | What |
|---|---|
| `Invoke-SyncoraSync.ps1` | The entry point (one run, then exit). |
| `lib/Config.ps1` | Defaults, the JSON file, environment and parameter overrides, the strict validator. |
| `lib/Log.ps1` | Content-free JSON-lines logging, rotation, retention, `status.json`. |
| `lib/ExitCodes.ps1` | The exit-code table and typed errors. |
| `config.example.json` | A complete configuration with the defaults. |
| `config.schema.json` | JSON Schema (draft 2020-12) for editors; it mirrors the validator (a test keeps them equal). |
| `VERSION` | The connector version, read at start. |
| `tests/` | Pester 5 tests and the CI runners (development only). |

## Running it

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Invoke-SyncoraSync.ps1 -Test
```

Parameters: `-ConfigPath <path>`, `-Test` (with `-Format Table|Json` and `-OutFile <path>`), `-SetToken`, `-ResetToken`, `-NonInteractive`, `-LogLevel debug|info|warn|error`, `-Quiet`, and `-WhatIf`. Only one of `-Test`, `-SetToken` and `-ResetToken` may be given; `-Format` and `-OutFile` need `-Test`.

## Configuration

The file is `%APPDATA%\Syncora\config.json` unless `-ConfigPath` or the `SYNCORA_CONFIG` environment variable names another. Copy `config.example.json` there and edit it. Precedence: parameters, then environment (`SYNCORA_SERVER_URL`, `SYNCORA_SOURCE_ID`, `SYNCORA_LOG_LEVEL`), then the file, then the defaults.

The validator is strict: an unknown key is an error, and every error names the file (or the environment variable or parameter), the JSON path and the expected value. It never repeats a string from the file, because filters and calendar names can hold calendar content. `sourceId` and `server.url` are required except with `-Test` and `-ResetToken`; the all-zero `sourceId` of the example means "not configured".

| Key | Values | Default |
|---|---|---|
| `server.url` | `https://...` (`http://` only for `localhost` or `127.0.0.1`), no user name, query or fragment | none |
| `server.timeoutSeconds` | 5-600 | 60 |
| `server.retries` | 0-10 | 3 |
| `server.proxy` | `http(s)://...` or `null` | `null` |
| `sourceId` | a GUID | none |
| `window.fromServer` | `true`/`false` | `true` |
| `window.pastDays` / `window.futureDays` | 0-365 / 1-365, together at most 400 | 7 / 60 |
| `outlook.calendars` | 1-50 names; `"default"` is the default calendar | `["default"]` |
| `outlook.includeAllDay` | `true`/`false` | `true` |
| `outlook.includeAvailability` | any of `free`, `tentative`, `busy`, `out_of_office`, `working_elsewhere` | all five |
| `privacy.subject` / `privacy.location` | `send` or `omit` | `send` / `omit` |
| `privacy.privateEvents` | `availabilityOnly` or `applyPolicy` | `availabilityOnly` |
| `privacy.stripLinksFromLocation` | `true`/`false` | `true` |
| `filters.excludeCategories` | up to 100 names | `[]` |
| `filters.excludeSubjectPatterns` | up to 100 .NET regular expressions | `[]` |
| `limits.maxEvents` | 1-3000 | 3000 |
| `logging.level` | `debug`, `info`, `warn`, `error` | `info` |
| `logging.directory` | an absolute path (`%VARIABLES%` expanded) or `null` | `null` (`%LOCALAPPDATA%\Syncora\logs`) |
| `logging.retentionDays` | 1-365 | 14 |
| `logging.maxFileMB` | 1-100 | 10 |
| `logging.console` | `auto` (interactive runs only), `always`, `never` | `auto` |
| `token.warnDaysBeforeExpiry` | 0-90 | 14 |

## Logs and status

- **Logs:** one JSON line per event in `%LOCALAPPDATA%\Syncora\logs\connector-YYYY-MM-DD.jsonl`, rolled to `connector-YYYY-MM-DD.1.jsonl`, `.2`, ... at `logging.maxFileMB`. Files older than `logging.retentionDays` are deleted at the start of a run. Every run writes `run.start` and `run.end` (with `exitCode`, `code` and `durationMs`) whatever the level.
- **Status:** `%LOCALAPPDATA%\Syncora\status.json` holds `lastRun`, `lastSuccessAt` and the last 20 runs, newest first.
- **No content:** every line has `ts`, `level`, `runId`, `event`, `connectorVersion` and `psVersion`, plus only fields from the whitelist in `lib/Log.ps1` (`$script:SyncoraFieldKinds`). Each field has a kind (a count, a code, a GUID, a timestamp, a host name ...); a value of another kind is written as `"<redacted>"`, and any other field is dropped and counted in `droppedFields`. An unexpected exception is logged by type name and HResult only, never by its message. The same rules apply to `status.json`.
- **Console:** an interactive run mirrors the log lines on standard error (standard output is kept for data); `-Quiet` prints nothing.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Success (including test mode) |
| 1 | Unexpected error |
| 2 | Configuration invalid or missing |
| 3 | Token missing, invalid, revoked or expired |
| 4 | Outlook unavailable |
| 5 | Server unreachable after retries |
| 6 | Snapshot refused by the server |
| 7 | Another run is in progress (named mutex `Local\Syncora.Connector`) |
| 8 | Partial: the snapshot was sent as incomplete |

## Development

Requirements: Pester 5.7.1 and PSScriptAnalyzer, for each shell you test with (Windows PowerShell 5.1 and PowerShell 7 keep separate module folders).

```powershell
Install-Module Pester -RequiredVersion 5.7.1 -Scope CurrentUser -Force -SkipPublisherCheck
Install-Module PSScriptAnalyzer -Scope CurrentUser -Force

powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-Tests.ps1   # Windows PowerShell 5.1
pwsh -NoProfile -File ./tests/Invoke-Tests.ps1                                      # PowerShell 7
pwsh -NoProfile -File ./tests/Invoke-Analyzer.ps1                                   # PSScriptAnalyzer
```

`Invoke-Tests.ps1` writes NUnit XML to `TestResults/` and exits 1 when a test fails. `Invoke-Analyzer.ps1` uses the default rules (`PSScriptAnalyzerSettings.psd1`; the tests use `tests/PSScriptAnalyzerSettings.psd1`) and exits 1 on any Error. CI runs both on `windows-latest`, under 5.1 and 7 (job "Windows connector (PowerShell 5.1 and 7)" in `.github/workflows/ci.yml`). Most tests also run on PowerShell 7 for Linux or macOS; tests of Windows-only parts are skipped there with `-Skip:(-not $IsWindowsLike)` (from `tests/TestHelpers.ps1`).

Rules for the source:

- It runs on Windows PowerShell 5.1: no `??`, `?.`, ternary, `&&`/`||`, `ForEach-Object -Parallel`, `ConvertFrom-Json -AsHashtable` (use `ConvertTo-SyncoraHashtable`) or `Test-Json`. `tests/Source.Tests.ps1` checks this, and the 5.1 CI run parses every file.
- Source files are ASCII. Files the connector writes are UTF-8 without a byte order mark (`[IO.File]::WriteAllText` with `New-Object Text.UTF8Encoding $false`; 5.1's `Set-Content -Encoding UTF8` writes one).
- Code runs under `Set-StrictMode -Version 2.0` and `$ErrorActionPreference = 'Stop'`.
- Nothing from Outlook, the token or a server response goes into a log, `status.json` or an error message: log through `Write-SyncoraLog` with whitelisted fields, and give `New-SyncoraError` a message that names fields and codes only.

### Where later issues plug in

- **The pipeline:** `Invoke-SyncoraPipeline -Context` in `Invoke-SyncoraSync.ps1` is the seam. The context holds `Mode` (`sync`, `test`, `set_token`, `reset_token`), `Config` (the validated ordered hashtable), `RunId`, `ConnectorVersion`, `Interactive`, `NonInteractive`, `Format`, `OutFile` and `Cmdlet` (call `$Context.Cmdlet.ShouldProcess(...)` before a change when it is not `$null`). It returns `@{ ExitCode = ...; Code = '...'; Status = @{ ...whitelisted fields... } }` or throws `New-SyncoraError`. The entry point logs `run.end` and writes `status.json` with the `Status` fields.
- **Errors:** `throw (New-SyncoraError -Code 'OUTLOOK_UNAVAILABLE' -Exit $SyncoraExit.OutlookUnavailable -Message '...')`. Any other exception ends the run with exit 1.
- **Logging:** `Write-SyncoraLog -Event 'snapshot.sent' -Level info -Data @{ received = 10; httpStatus = 201 }`. A new field is added to `$script:SyncoraFieldKinds` in `lib/Log.ps1` with a test.
- **Status:** the token fields (`tokenExpiresAt`, `daysToExpiry`) and counts are already whitelisted; return them in the pipeline's `Status`. `Read-SyncoraStatus` reads the file back (for `Get-SyncoraStatus.ps1`), and `Get-SyncoraExitMeaning` turns an exit code into its meaning.
- **New files** go in `lib/` and are dot-sourced by the entry point next to the others.
