# Syncora Windows connector

The Windows PowerShell connector reads selected events from Classic Outlook Desktop, applies the privacy policy on this machine and submits a bounded snapshot to a Syncora server (epic E02, #18). It runs on Windows PowerShell 5.1 (inbox) and PowerShell 7, with no third-party module at run time.

**Status: foundation (E02.3, #21) and the Outlook reader (E02.4, #22).** The entry point loads and validates the configuration, logs, records its status and guards against a second run. In sync and test modes it reads Classic Outlook over the window, applies the privacy policy and builds and validates the snapshot; it does not print it (E02.5, #23) or send it (#25) yet. The user guide (install, schedule, token) comes with E02.9.

## Files

| Path | What |
|---|---|
| `Invoke-SyncoraSync.ps1` | The entry point (one run, then exit). |
| `lib/Config.ps1` | Defaults, the JSON file, environment and parameter overrides, the strict validator. |
| `lib/Log.ps1` | Content-free JSON-lines logging, rotation, retention, `status.json`. |
| `lib/ExitCodes.ps1` | The exit-code table and typed errors. |
| `lib/Outlook.ps1` | Classic Outlook through COM: detection, calendars, reading, mapping, ids. |
| `lib/Privacy.ps1` | The privacy policy and filters (pure functions; ports of the server's `sanitizeLocation` and `sanitizeSubject`). |
| `lib/Snapshot.ps1` | The scan window; building, validating and serialising the snapshot. |
| `lib/TimeZones.ps1` | Windows time zone ids to IANA names. |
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
| `privacy.subject` / `privacy.location` | `send` or `omit` | `omit` / `omit` |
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

## Reading Outlook

The connector reads **Classic Outlook for Windows** through COM (`Outlook.Application`, the MAPI namespace). New Outlook has no COM interface.

- **Calendars** (`outlook.calendars`): `default` is the default calendar; an entry starting with `\\` is a folder path such as `\\Mailbox - Person A\Calendar\Team` (names compared ignoring case); anything else is a store's display name and means that store's default calendar. An entry that is not found, or a folder that does not hold appointments, makes the snapshot incomplete (exit 8) and is logged as `CALENDAR_NOT_FOUND` with its index only.
- **Reading:** `Items.Sort('[Start]')`, `IncludeRecurrences = $true` (each occurrence, never the series master), `Restrict` on the window in the user's short date and time format, one day wider on each side, then `GetFirst`/`GetNext`. The exact window is enforced again on `StartUTC`/`EndUTC`, so a filter Outlook reads differently can never widen what is sent.
- **What is read:** start, end (local and UTC), all-day, the start time zone's id, busy status, sensitivity, recurring, `GlobalAppointmentID` (or `EntryID`), categories, and the subject and location only when the policy or a subject filter needs them. Never recipients, organizer, body, attachments or attendee lists (no Object Model Guard prompt).
- **Mapping:** timed events as UTC (`2026-03-08T09:30:00Z`); all-day events as the local dates Outlook stores (`2026-03-12` to `2026-03-13`, end exclusive); `timeZone` from the Windows zone mapped to IANA (`lib/TimeZones.ps1`, CLDR), left out when unknown; `BusyStatus` 0-4 to `free`, `tentative`, `busy`, `out_of_office`, `working_elsewhere`, anything else `unknown`; sensitivity private or confidential gives `private: true`.
- **Ids:** the lowercase hex SHA-256 of `GlobalAppointmentID|<start UTC>` (`EntryID` when the former is empty): stable across runs, one per occurrence, and revealing nothing. Raw Outlook ids never leave `lib/Outlook.ps1`. The same occurrence in two selected calendars is sent once.
- **Privacy, applied before an event leaves the reader:** subjects are omitted by default (`privacy.subject: send` is the opt-in; e-mail addresses are removed). A sent location has links, e-mail addresses, phone numbers and meeting codes removed (`stripLinksFromLocation`, the server's rules) or is only trimmed and clipped to 500 characters. Private events are availability only unless `privateEvents` is `applyPolicy`.
- **Filters:** `excludeCategories` (exact names, ignoring case; commas and semicolons separate Outlook's list), `excludeSubjectPatterns` (.NET regular expressions, case-insensitive, 100 ms per match; a match that times out drops the event), `includeAllDay` and `includeAvailability` drop events entirely; they are counted (`filtered`), never logged. `unknown` availability counts as `busy` for `includeAvailability`.
- **Complete:** `true` only when every calendar was found and read without error, no item had to be left out as unreadable, and the events kept did not pass `limits.maxEvents`. Otherwise the run exits 8 (`SNAPSHOT_INCOMPLETE`); the server never deletes on an incomplete snapshot.
- **Window:** local midnight `window.pastDays` ago to local midnight `window.futureDays` ahead, sent as UTC; clipped to 400 days.
- **Outlook unavailable (exit 4):** `NEW_OUTLOOK` (New Outlook switched on, or only New Outlook installed), `OUTLOOK_NOT_INSTALLED`, `NO_PROFILE` (the profile cannot be opened, or has no default store), `COM_ERROR` (anything else; the log holds the HResult and type only).
- COM objects are released as soon as they are used. The connector never quits Outlook: it may be the person's open Outlook.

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

`Invoke-Tests.ps1` writes NUnit XML to `TestResults/` and exits 1 when a test fails. `Invoke-Analyzer.ps1` uses the default rules (`PSScriptAnalyzerSettings.psd1`; the tests use `tests/PSScriptAnalyzerSettings.psd1`) and exits 1 on any Error. CI runs both on `windows-latest`, under 5.1 and 7 (job "Windows connector (PowerShell 5.1 and 7)" in `.github/workflows/ci.yml`). Most tests also run on PowerShell 7 for Linux or macOS; tests of Windows-only parts are skipped there with `-Skip:(-not $IsWindowsLike)` (from `tests/TestHelpers.ps1`). The Outlook tests use a fake COM object model (`tests/FakeOutlook.ps1`) whose appointments record any read of a property the connector must never touch. Produced snapshots are checked against `packages/contract/schema/snapshot.schema.json` with `Test-Json` on PowerShell 7.4+ and with ajv when the repository's `node_modules` is installed (otherwise those tests are skipped). `tests/fixtures/policy-cases.json` holds inputs and the server's own `sanitizeLocation`/`sanitizeSubject` results; the PowerShell ports must give the same.

Rules for the source:

- It runs on Windows PowerShell 5.1: no `??`, `?.`, ternary, `&&`/`||`, `ForEach-Object -Parallel`, `ConvertFrom-Json -AsHashtable` (use `ConvertTo-SyncoraHashtable`) or `Test-Json`. `tests/Source.Tests.ps1` checks this, and the 5.1 CI run parses every file.
- Source files are ASCII. Files the connector writes are UTF-8 without a byte order mark (`[IO.File]::WriteAllText` with `New-Object Text.UTF8Encoding $false`; 5.1's `Set-Content -Encoding UTF8` writes one).
- Code runs under `Set-StrictMode -Version 2.0` and `$ErrorActionPreference = 'Stop'`.
- Nothing from Outlook, the token or a server response goes into a log, `status.json` or an error message: log through `Write-SyncoraLog` with whitelisted fields, and give `New-SyncoraError` a message that names fields and codes only.

### Where later issues plug in

- **The pipeline:** `Invoke-SyncoraPipeline -Context` in `Invoke-SyncoraSync.ps1` is the seam. The context holds `Mode` (`sync`, `test`, `set_token`, `reset_token`), `Config` (the validated ordered hashtable), `RunId`, `ConnectorVersion`, `Interactive`, `NonInteractive`, `Format`, `OutFile` and `Cmdlet` (call `$Context.Cmdlet.ShouldProcess(...)` before a change when it is not `$null`). It returns `@{ ExitCode = ...; Code = '...'; Status = @{ ...whitelisted fields... } }` or throws `New-SyncoraError`. The entry point logs `run.end` and writes `status.json` with the `Status` fields.
- **The snapshot:** in sync and test modes the pipeline leaves the validated snapshot on `$Context.Snapshot` (an ordered hashtable; `ConvertTo-SyncoraSnapshotJson -Snapshot ... [-Pretty]` serialises it). Test-mode output (#23) and sending (#25) start from there.
- **Errors:** `throw (New-SyncoraError -Code 'SERVER_UNREACHABLE' -Exit $SyncoraExit.ServerUnreachable -Message '...')`. Any other exception ends the run with exit 1.
- **Logging:** `Write-SyncoraLog -Event 'snapshot.sent' -Level info -Data @{ received = 10; httpStatus = 201 }`. A new field is added to `$script:SyncoraFieldKinds` in `lib/Log.ps1` with a test.
- **Status:** the token fields (`tokenExpiresAt`, `daysToExpiry`) and counts are already whitelisted; return them in the pipeline's `Status`. `Read-SyncoraStatus` reads the file back (for `Get-SyncoraStatus.ps1`), and `Get-SyncoraExitMeaning` turns an exit code into its meaning.
- **New files** go in `lib/` and are dot-sourced by the entry point next to the others.
