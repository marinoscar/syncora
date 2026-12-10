# Syncora Windows connector

The Windows PowerShell connector reads selected events from Classic Outlook Desktop, applies the privacy policy on this machine and submits a bounded snapshot to a Syncora server (epic E02, #18). It runs on Windows PowerShell 5.1 (inbox) and PowerShell 7, with no third-party module at run time.

**Status: foundation (E02.3, #21), the Outlook reader (E02.4, #22), test mode (E02.5, #23), the token (E02.6, #24), sending (E02.7, #25) and install, schedule, status and uninstall (E02.8, #26).** The entry point loads and validates the configuration, logs, records its status and guards against a second run. A sync run first checks the saved personal access token with the server (see "Token"), then reads Classic Outlook over the window, applies the privacy policy, builds and validates the snapshot and sends it (see "Sending"); `-Test` prints it instead (see "Test mode"). `Install-SyncoraConnector.ps1` installs it per user and schedules it with no window (see "Install and schedule"). The user guide comes with E02.9.

## Files

| Path | What |
|---|---|
| `Invoke-SyncoraSync.ps1` | The entry point (one run, then exit). |
| `Install-SyncoraConnector.ps1` | Installs for the current user and registers the scheduled task (see "Install and schedule"). |
| `Get-SyncoraStatus.ps1` | The last run, the task, the token's expiry and the last problems in the log; `-Json`, `-History`. |
| `Uninstall-SyncoraConnector.ps1` | Removes the task and the program files; `-Purge` also the configuration, token, logs and status. |
| `lib/Config.ps1` | Defaults, the JSON file, environment and parameter overrides, the strict validator. |
| `lib/Log.ps1` | Content-free JSON-lines logging, rotation, retention, `status.json`. |
| `lib/ExitCodes.ps1` | The exit-code table and typed errors. |
| `lib/Outlook.ps1` | Classic Outlook through COM: detection, calendars, reading, mapping, ids. |
| `lib/Privacy.ps1` | The privacy policy and filters (pure functions; ports of the server's `sanitizeLocation` and `sanitizeSubject`). |
| `lib/Snapshot.ps1` | The scan window; building, validating, capping (`maxSnapshotEvents`) and serialising the snapshot. |
| `lib/TestMode.ps1` | `-Test` output (the table and the JSON, `-OutFile`) and `Assert-SyncoraNetworkAllowed`. |
| `lib/Api.ps1` | The HTTP layer (`Invoke-SyncoraHttp`), the session call (`Get-SyncoraSession`) and the snapshot request with its retries (`Send-SyncoraSnapshot`); the only file that makes a request. |
| `lib/Token.ps1` | The personal access token: DPAPI storage, the start-up check, the prompt, `-SetToken`, `-ResetToken`. |
| `lib/TimeZones.ps1` | Windows time zone ids to IANA names. |
| `lib/Install.ps1` | Install, upgrade and uninstall: the version folders, the `current` junction, `config.json`, the task definition (`Get-SyncoraTaskDefinition`) and small wrappers around every Windows-only call. |
| `lib/StatusReport.ps1` | `Get-SyncoraStatus.ps1`'s report: exit-code and Task Scheduler result meanings, the next step in words, the log's last problems. |
| `config.example.json` | A complete configuration with the defaults. |
| `config.schema.json` | JSON Schema (draft 2020-12) for editors; it mirrors the validator (a test keeps them equal). |
| `VERSION` | The connector version, read at start. |
| `tests/` | Pester 5 tests and the CI runners (development only; never installed). |
| `tools/spike/` | The windowless-run probe kit of E02.1 (#19; development only; never installed, not in the release ZIP). |

## Running it

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Invoke-SyncoraSync.ps1 -Test
```

Parameters: `-ConfigPath <path>`, `-Test` (with `-Format Table|Json` and `-OutFile <path>`; see "Test mode"), `-SetToken`, `-ResetToken`, `-NonInteractive`, `-LogLevel debug|info|warn|error`, `-Quiet`, and `-WhatIf`. Only one of `-Test`, `-SetToken` and `-ResetToken` may be given; `-Format` and `-OutFile` need `-Test`.

## Test mode

`-Test` runs everything a real run does on this machine (Outlook, the filters, the privacy policy, building and validating the snapshot) and prints the result instead of sending it, so you can see exactly what would leave the machine before you schedule the connector.

```powershell
.\Invoke-SyncoraSync.ps1 -Test
.\Invoke-SyncoraSync.ps1 -Test -Format Json
.\Invoke-SyncoraSync.ps1 -Test -Format Json -OutFile "$env:TEMP\snapshot.json"
```

- **`-Format Table`** (the default): one row per event, with start and end in local time (an all-day event shows its dates, the end date exclusive), the title and the location as they will be sent, availability, private and recurring. `(withheld)` means the privacy policy keeps the subject on this machine and the server shows the source's generic title (Busy by default); `(none)` means the event has no subject; `-` means no location is sent. Long text is cut with `...` so the table fits a 120-column console. A summary follows: the window (local and UTC), the events to send, filtered out, duplicates and invalid, the events per calendar (by index and configured name), the events per availability, the complete flag (with the reason when it is not complete) and warnings.
- **`-Format Json`**: the exact snapshot body, indented. Standard output holds the JSON and nothing else (the console log lines are on standard error), so it can be piped or redirected.
- **`-OutFile <path>`**: also writes the JSON (indented, UTF-8 without a byte order mark) to the file; the folder must exist. With `-Format Table` the table is still printed and a last line says where the file is; with `-Format Json` that note goes to standard error. The file is what `syncora snapshot validate <file>` and `syncora snapshot push --source <id> <file>` read, from any machine. Prefer `-OutFile` to `> file` on Windows PowerShell 5.1, which redirects as UTF-16.
- **No token and no network.** Test mode never reads the token and never calls the server: it needs no `credential.xml`, no `sourceId` and no `server.url`. The pipeline returns before the sending step, and `Assert-SyncoraNetworkAllowed`, which every request calls first, throws in test mode.
- **Window:** `window.pastDays` and `window.futureDays`. `window.fromServer` is ignored in test mode, and the output says so.
- **Exit codes:** 0 when the snapshot is built and valid; 8 when it is incomplete (it is still printed, with the reason); 2 and 4 as in a real run (configuration, Outlook).
- **`-Quiet`** silences the console log lines and the `-OutFile` note on standard error; the table or JSON you asked for is still printed.
- **Logs:** `test.output` with `mode: "test"`, the format and counts only. The console and `-OutFile` are the only places test mode shows event content, because you asked for it.

A sample of the table (invented events, from `tests/fixtures/test-mode-table.txt`):

```text
Start             End               Title                       Location          Availability       Private  Recurring
----------------  ----------------  --------------------------  ----------------  -----------------  -------  ---------
2026-03-10 09:30  2026-03-10 10:30  Team planning               Room 5            busy               no       yes
2026-03-10 13:00  2026-03-10 15:00  Quarterly budget review...  Building B fl...  tentative          no       no
2026-03-11 08:00  2026-03-11 09:00  (withheld)                  -                 busy               yes      no
2026-03-12        2026-03-14        Conference                  -                 out_of_office      no       no
2026-03-13 14:00  2026-03-13 16:00  Focus time                  Home office       working_elsewhere  no       no
2026-03-16 11:00  2026-03-16 11:30  (none)                      -                 free               no       no

Title and location are shown as they will be sent.
Times are local (Syncora Test Zone). All-day events show their dates; the end date is exclusive.
(withheld): the subject stays on this machine; the server shows the source's generic title (Busy by default).
(none): the event has no subject to send; the server shows the source's generic title.
-: no location is sent. The server applies its own field policy again before storing.

Summary
Window        2026-03-02 00:00 to 2026-04-08 00:00 local (window.pastDays 7, window.futureDays 30)
              2026-03-02T05:00:00Z to 2026-04-08T05:00:00Z UTC, as sent
Events        6 to send, 1 filtered out, 1 duplicate(s) sent once
Calendars     #0 "default": 5 event(s)
              #1 "Org Alpha shared": 1 event(s)
Availability  free 1, busy 2, tentative 1, out_of_office 1, working_elsewhere 1
Complete      yes
Warnings      - window.fromServer is ignored in test mode; the window comes from window.pastDays and window.futureDays.
              - A real run uses the window the server asks for, when it gives one.
```

## Token

The connector signs in to Syncora with a **personal access token** (PAT, `pat_...`) that needs `calendar:write` (the contributor and organization admin roles carry it). Make one in the web app at `<server>/settings/tokens`.

- **First run:** run the connector once in a console, as the Windows user the scheduled task will use: `.\Invoke-SyncoraSync.ps1 -SetToken` (or a normal run, which asks when there is no token). Paste the token at "Paste a personal access token from <server>/settings/tokens"; the input is masked. It must start with `pat_`, and the connector checks it with the server (`GET /api/connector/session`) before saving it. You have 3 attempts; then the run ends with exit 3. `-SetToken` prints the name of the user the token belongs to and its expiry date, then exits 0.
- **Where it is stored:** `%LOCALAPPDATA%\Syncora\credential.xml`, encrypted with Windows DPAPI for the current user (`ConvertFrom-SecureString`). **Only this Windows user, on this machine, can decrypt it**: another account, an administrator reading the file, or a copy of the file on another machine gets nothing usable (DPAPI's keys come from the user's Windows sign-in; a password reset by an administrator also makes it unreadable, and the connector then asks again). The file's permissions are reduced to this user alone (inheritance removed). It holds the encrypted token, when it was saved, the server's host name and the token's last known expiry; never the token as text. The token is never written to `config.json`, an environment variable, a log, `status.json` or an error message.
- **Each sync run** checks the token with the server before reading Outlook:
  - accepted: the run goes on. When the token expires within `token.warnDaysBeforeExpiry` days (default 14; 0 turns the warning off), the log has `token.expiring` (warn), `status.json` has `tokenExpiresAt` and `daysToExpiry`, and an interactive run says so on the console.
  - refused (HTTP 401: invalid, expired or revoked), missing, unreadable (`TOKEN_UNREADABLE`: a damaged file, or one encrypted for another user) or saved for another server (`TOKEN_SERVER_CHANGED`; it is never sent to a different server): an interactive run asks for a new one; a headless run never asks (see below).
  - the server cannot be reached (network, HTTP 5xx or 429): the run ends with exit 5 (`SERVER_UNREACHABLE`) and **the token is kept**; the next run tries again.
  - HTTP 403 (the token lacks `calendar:write`, `TOKEN_FORBIDDEN`) or 404 (unknown `sourceId`, `SOURCE_NOT_FOUND`): exit 6.
- **A scheduled (headless) run without a valid token** never prompts: it writes `state: "token_required"` to `status.json`, logs `TOKEN_REQUIRED` (no token), `TOKEN_REJECTED` (refused) or `TOKEN_EXPIRED` (refused, and past its last known expiry), and exits 3 before Outlook is read. Run `-SetToken` in a console to fix it. "Interactive" means an interactive Windows session, no `-NonInteractive`, and standard input not redirected.
- **Renewal:** make a new token in the web app before the old one expires, then run `-SetToken`; it replaces the saved one.
- **Revocation:** revoke the token in the web app (`/settings/tokens`); the next run gets 401 and asks for a new one (headless: exit 3). Revoke it there too when this machine is lost or given away.
- **`-ResetToken`** deletes the saved token (`-WhatIf` shows what it would do) and exits 0.
- **Not on Linux or macOS:** PowerShell 7 there has no DPAPI, so the connector refuses to store a token (`TOKEN_STORE_UNSUPPORTED`).

The connector sends requests through the system proxy (with your Windows credentials) unless `server.proxy` names one, uses TLS 1.2 or later, never follows a redirect (the token goes only to `server.url`), and identifies itself as `SyncoraConnector/<version> (PowerShell <version>)`.

## Sending

A sync run sends the snapshot with `POST <server.url>/api/sources/<sourceId>/snapshots` (`docs/connector-api.md`, section 3), right after Outlook is read.

- **What is sent:** exactly the snapshot `-Test -Format Json` shows for the same window and configuration: the window, `complete`, when it was built, the connector's name and version, and one entry per event (an opaque id, start, end, all-day, time zone, availability, private, recurring, and the subject and location only when the privacy policy sends them). Headers: `Authorization: Bearer <token>` (the token is turned into text for that header only, at each attempt), `Content-Type: application/json`, `Idempotency-Key` and the `User-Agent`.
- **At most `server.maxSnapshotEvents` events** (from the session call; 3000 when it gives none). A snapshot with more is cut to that many and sent with `complete: false`, so the server never deletes an event because it was cut off here, and the run exits 8. The log has `snapshot.capped`.
- **Idempotency:** one key per run (the run's id, a GUID), the same on every retry of the run. When an attempt reached the server but its answer was lost, the retry is answered `replayed` and nothing is applied twice. The next run sends a new snapshot with a new key.
- **Retries:** a network error, HTTP 5xx or 429 is retried up to `server.retries` times (so `retries + 1` attempts). The wait is the server's `Retry-After` when it sends one (seconds or an HTTP date, at most 300 s), otherwise exponential backoff with jitter: 2 s doubled per attempt, at most 60 s, then 50-100 % of that. Each retry logs `snapshot.retry` (the attempt, the status or network code, the wait). Any other answer is final and never retried.
- **Results:** `snapshot.sent` (info) logs `status` (`applied`, or `replayed`), `received`, `added`, `updated`, `deleted`, `unchanged`, `pushQueued` (the server queued a push to Google; `pushJobId` is its id), `snapshotId`, `attempts`, `durationMs` and `complete`. `status.json` keeps the same counts for the run.
- **What the exit codes mean here:**
  - **0:** the server applied (or replayed) a complete snapshot.
  - **8 (`SNAPSHOT_PARTIAL`):** the snapshot was sent and applied as incomplete (a calendar missing or unreadable, an unreadable item, `limits.maxEvents`, or the server's `maxSnapshotEvents`): new and changed events are applied, nothing is deleted.
  - **5 (`SERVER_UNREACHABLE`):** no answer, 5xx or 429 on every attempt. Nothing is lost: the next run sends a fresh snapshot. `status.json` says `nextStep: check_network`.
  - **6:** the server refused the snapshot and it is not retried: `TOKEN_FORBIDDEN` (403, the token lacks `calendar:write`), `SOURCE_NOT_FOUND` (404), `SNAPSHOT_TOO_LARGE` (413, the body is over 2 MiB: narrow the window or the calendars), or `SNAPSHOT_REFUSED` (400 or any other status). The log has the server's error **code** (`serverCode`, such as `INVALID_SNAPSHOT` or `BAD_REQUEST`) and how many issues it listed (`issues`), never its message or the issue text, which could echo content.
  - **3 (`TOKEN_REJECTED`):** HTTP 401 while sending: the token was revoked or expired during the run. The run never prompts here, even in a console; the saved token is kept and `status.json` says `state: token_required`. Run `-SetToken`.
- `-WhatIf` reads Outlook and builds the snapshot but does not send it (`snapshot.skipped`).

## Install and schedule

From the extracted ZIP, in a normal (not administrator) PowerShell window:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-SyncoraConnector.ps1 -ServerUrl https://syncora.example.com -SourceId <id>
```

`<id>` is the source's id from Sources in the Syncora web app. Without `-ServerUrl` or `-SourceId` the installer asks for them. No administrator rights are needed and the execution policy is never changed (`-ExecutionPolicy Bypass` applies to that one process). What it does:

1. **Copies** the package (everything but `tests/`, `tools/` and `TestResults/`) to `%LOCALAPPDATA%\Syncora\Connector\<version>\` and runs `Unblock-File` on each file.
2. **Points `%LOCALAPPDATA%\Syncora\Connector\current`** at that folder. `current` is a directory junction (no administrator rights needed); the task always runs from it.
3. **Creates `%APPDATA%\Syncora\config.json`** from `config.example.json` when there is none, with `server.url`, `sourceId` and `$schema` (an absolute `file:///` address of `current\config.schema.json`, so an editor validates the file wherever it is). An existing `config.json` is never changed. The installer then validates the file and warns if it has a problem.
4. **Asks for the token** (`Invoke-SyncoraSync.ps1 -SetToken`, see "Token") when none is saved; `-SetToken` asks even then, `-SkipToken` never asks.
5. **Runs `-Test` once** and shows its table and summary, so you see what will be sent (`-SkipTest` skips it).
6. **Registers the task `\Syncora\Connector Sync`** (`-NoSchedule` skips it), then prints the version, the paths, the task, its next run and the status and uninstall commands.

`-WhatIf` shows every change without making it. Exit codes: 0, 2 (invalid `-ServerUrl` or `-SourceId`, or none and nobody to ask, `-NonInteractive`), 1 (anything else).

**The task** ([docs/decisions/connector-windowless-run.md](../../docs/decisions/connector-windowless-run.md)): it runs as you, **only when you are logged on** (a locked screen counts), not elevated; at log on + 2 minutes, then every `-IntervalMinutes` (default 60, 15 to 1440) with no end; never a second instance while one runs; stopped after 15 minutes; started as soon as possible after a missed start; also on battery. It is not hidden in Task Scheduler. The command line (default launcher):

```text
C:\Windows\System32\conhost.exe --headless "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Users\<you>\AppData\Local\Syncora\Connector\current\Invoke-SyncoraSync.ps1" -NonInteractive
```

started in the `current` folder. The last `-NonInteractive` is the connector's: a scheduled run never asks for a token (exit 3 and `state: token_required` instead). The task's **Last Run Result** is the connector's exit code (see "Exit codes").

**The launcher** (`-Launcher`): `Conhost` (default) starts PowerShell through `conhost.exe --headless`, so no window appears. `Hidden` starts `powershell.exe -WindowStyle Hidden` directly; it **flashes a console window at each run**, and is meant only for machines where endpoint protection blocks `conhost --headless`. A signed launcher is the planned fallback (the decision record describes it).

**Status:**

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Syncora\Connector\current\Get-SyncoraStatus.ps1"
```

shows the installed version and the configuration file; the last run from `status.json` (time, mode, exit code and its meaning, the code, the counts and the next step in words); the last success; the token (saved or not, its expiry from the last run that checked it); the task's state, last run time, **last result** (a connector exit code 0-8 with its meaning, or a Windows or Task Scheduler code in hex, such as `0x00041301` running, `0x8004131F` an instance was already running, `0x800710E0` refused by a policy or the user was not logged on) and next run; and the last 5 warnings and errors of the log (time, level, event and code only). `-Json` prints the same as one JSON object; `-History` adds the last 20 runs.

**Upgrade:** extract the new ZIP and run its `Install-SyncoraConnector.ps1` again (no `-ServerUrl` needed: `config.json` and the token are kept). The new version goes beside the old one, `current` moves to it and the task is registered again. The previous version's folder is kept, so going back is running the old package's installer again; older folders are removed. Re-installing the same version keeps its files unless `-Force`. Run the installer from the extracted package, never from the installed folder.

**Uninstall:**

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Syncora\Connector\current\Uninstall-SyncoraConnector.ps1"          # task and program files
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Syncora\Connector\current\Uninstall-SyncoraConnector.ps1" -Purge   # also config, token, logs, status
```

The first removes the task (and the `\Syncora\` task folder when empty) and `%LOCALAPPDATA%\Syncora\Connector`, and keeps `config.json`, `credential.xml`, the logs and `status.json`. `-Purge` also deletes those (it asks first unless `-Force`; with a custom `logging.directory` only the connector's `connector-*.jsonl` files there). `-WhatIf` shows what would go. **Synchronized events are not touched**, in Google Calendar or on the Syncora server: remove them in the web app (Sources, the source, **Remove synced events**) or with `syncora sync remove <sourceId> --yes`. After `-Purge`, also revoke the token in the web app (`/settings/tokens`).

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
| `window.fromServer` | `true`/`false`: a sync run scans the window the server gives in the session call (`source.window`), falling back to `pastDays`/`futureDays` when it is unusable; test mode always uses `pastDays`/`futureDays` | `true` |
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
- **Complete:** `true` only when every calendar was found and read without error, no item had to be left out as unreadable, and the events kept did not pass `limits.maxEvents`. Otherwise the run exits 8 (`SNAPSHOT_INCOMPLETE` in test mode; `SNAPSHOT_PARTIAL` once a sync run has sent it as incomplete); the server never deletes on an incomplete snapshot.
- **Window:** with `window.fromServer` (the default), the window the server asks for in the session call; otherwise (and in test mode) local midnight `window.pastDays` ago to local midnight `window.futureDays` ahead, sent as UTC; clipped to 400 days. The log's `window.selected` says which (`windowSource`: `server` or `local`).
- **Outlook unavailable (exit 4):** `NEW_OUTLOOK` (New Outlook switched on, or only New Outlook installed), `OUTLOOK_NOT_INSTALLED`, `NO_PROFILE` (the profile cannot be opened, or has no default store), `COM_ERROR` (anything else; the log holds the HResult and type only).
- COM objects are released as soon as they are used. The connector never quits Outlook: it may be the person's open Outlook.

## Logs and status

- **Logs:** one JSON line per event in `%LOCALAPPDATA%\Syncora\logs\connector-YYYY-MM-DD.jsonl`, rolled to `connector-YYYY-MM-DD.1.jsonl`, `.2`, ... at `logging.maxFileMB`. Files older than `logging.retentionDays` are deleted at the start of a run. Every run writes `run.start` and `run.end` (with `exitCode`, `code` and `durationMs`) whatever the level.
- **Status:** `%LOCALAPPDATA%\Syncora\status.json` holds `lastRun`, `lastSuccessAt` and the last 20 runs, newest first. Each run has its time (`startedAt`, `endedAt`, `durationMs`), `mode`, `exitCode` and `code`; the counts it got to (`events`, `filtered`, `calendars`, `complete`, the window, and after sending `status`, `received`, `added`, `updated`, `deleted`, `unchanged`, `pushQueued`, `attempts`, `snapshotId`); the token's `tokenExpiresAt` and `daysToExpiry`; `state: token_required` when a token is needed; and, when the run did not succeed, a `nextStep` word: `run_set_token` (exit 3), `check_network` (5), `check_config` (2; 6 for an unknown source or a snapshot too large; 8), `open_outlook` or `use_classic_outlook` (4), `contact_admin` (6: the token lacks `calendar:write`, or the server refused the snapshot), `wait` (7), `see_log` (1). A refusal also has `httpStatus` and `serverCode`.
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
| 5 | Server unreachable after retries (network, 5xx, 429) |
| 6 | Refused by the server (403, 404, 413, 400 and other 4xx); not retried |
| 7 | Another run is in progress (named mutex `Local\Syncora.Connector`) |
| 8 | Partial: the snapshot was sent as incomplete; nothing was deleted |

## Development

Requirements: Pester 5.7.1 and PSScriptAnalyzer, for each shell you test with (Windows PowerShell 5.1 and PowerShell 7 keep separate module folders).

```powershell
Install-Module Pester -RequiredVersion 5.7.1 -Scope CurrentUser -Force -SkipPublisherCheck
Install-Module PSScriptAnalyzer -Scope CurrentUser -Force

powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-Tests.ps1   # Windows PowerShell 5.1
pwsh -NoProfile -File ./tests/Invoke-Tests.ps1                                      # PowerShell 7
pwsh -NoProfile -File ./tests/Invoke-Analyzer.ps1                                   # PSScriptAnalyzer
```

`Invoke-Tests.ps1` writes NUnit XML to `TestResults/` and exits 1 when a test fails. `Invoke-Analyzer.ps1` uses the default rules (`PSScriptAnalyzerSettings.psd1`; the tests use `tests/PSScriptAnalyzerSettings.psd1`) and exits 1 on any Error. CI runs both on `windows-latest`, under 5.1 and 7 (job "Windows connector (PowerShell 5.1 and 7)" in `.github/workflows/ci.yml`). Most tests also run on PowerShell 7 for Linux or macOS; tests of Windows-only parts are skipped there with `-Skip:(-not $IsWindowsLike)` (from `tests/TestHelpers.ps1`). The Outlook tests use a fake COM object model (`tests/FakeOutlook.ps1`) whose appointments record any read of a property the connector must never touch. Produced snapshots are checked against `packages/contract/schema/snapshot.schema.json` with `Test-Json` on PowerShell 7.4+ and with ajv when the repository's `node_modules` is installed (otherwise those tests are skipped). `tests/fixtures/policy-cases.json` holds inputs and the server's own `sanitizeLocation`/`sanitizeSubject` results; the PowerShell ports must give the same. Sending is tested with a fake HTTP layer (`tests/Send.Tests.ps1` mocks `Invoke-SyncoraHttp`, and `Wait-SyncoraRetry` so no test sleeps) and once over real HTTP against the loopback test server (`Start-SyncoraTestHttpServer` in `tests/TestHelpers.ps1`, which `tests/Token.Tests.ps1` also uses). Test mode's table and JSON are compared with golden files (`tests/fixtures/test-mode-table.txt`, `test-mode-snapshot.json`) built from the fake Outlook with a fixed clock and time zone; after a deliberate change, set `$env:SYNCORA_UPDATE_FIXTURES = '1'`, run the tests and review the diff.

Rules for the source:

- It runs on Windows PowerShell 5.1: no `??`, `?.`, ternary, `&&`/`||`, `ForEach-Object -Parallel`, `ConvertFrom-Json -AsHashtable` (use `ConvertTo-SyncoraHashtable`) or `Test-Json`. `tests/Source.Tests.ps1` checks this, and the 5.1 CI run parses every file.
- Source files are ASCII. Files the connector writes are UTF-8 without a byte order mark (`[IO.File]::WriteAllText` with `New-Object Text.UTF8Encoding $false`; 5.1's `Set-Content -Encoding UTF8` writes one).
- Code runs under `Set-StrictMode -Version 2.0` and `$ErrorActionPreference = 'Stop'`.
- Nothing from Outlook, the token or a server response goes into a log, `status.json` or an error message: log through `Write-SyncoraLog` with whitelisted fields, and give `New-SyncoraError` a message that names fields and codes only.

### Where later issues plug in

- **The pipeline:** `Invoke-SyncoraPipeline -Context` in `Invoke-SyncoraSync.ps1` is the seam. The context holds `Mode` (`sync`, `test`, `set_token`, `reset_token`), `Config` (the validated ordered hashtable), `RunId`, `ConnectorVersion`, `Interactive`, `NonInteractive`, `Format`, `OutFile` and `Cmdlet` (call `$Context.Cmdlet.ShouldProcess(...)` before a change when it is not `$null`). It returns `@{ ExitCode = ...; Code = '...'; Status = @{ ...whitelisted fields... } }` or throws `New-SyncoraError`. The entry point logs `run.end` and writes `status.json` with the `Status` fields.
- **The snapshot:** in sync and test modes the pipeline leaves the validated snapshot on `$Context.Snapshot` (an ordered hashtable; `ConvertTo-SyncoraSnapshotJson -Snapshot ... [-Pretty]` serialises it), and the reader's counts on `$Context.Read`. Test mode prints it (`Write-SyncoraTestOutput`) and returns; sync mode goes on to `Invoke-SyncoraSnapshotSend`, which caps it (`Limit-SyncoraSnapshotEvent`), sends it (`Send-SyncoraSnapshot`) and leaves the HTTP outcome on `$Context.SendResult` and the key on `$Context.IdempotencyKey`.
- **Token (#24):** in sync mode `Resolve-SyncoraToken` runs before Outlook is read and leaves `$Context.Token` (a `SecureString`), `$Context.Session` (the session call's `data`: `user`, `credential`, `source` with `window` and `policy`, `server` with `maxSnapshotEvents`), `$Context.TokenExpiry` and `$Context.TokenStatus` (merged into the run's status). Turn the token into text only for the `Authorization` header, at the request: `'Bearer ' + (Get-SyncoraPlainToken -Token $Context.Token)`.
- **Network:** every request goes through `Invoke-SyncoraHttp -Method -Uri -Headers -Body -TimeoutSeconds -Proxy -Context` in `lib/Api.ps1`. It calls `Assert-SyncoraNetworkAllowed` first (it throws `NETWORK_IN_TEST_MODE` in test mode), never throws for an HTTP status or a network failure, and returns `@{ Status; Headers (lower-case names, for Retry-After); Body (parsed JSON or $null); NetworkError (NETWORK_TIMEOUT, NETWORK_DNS, NETWORK_CONNECT, NETWORK_TLS, NETWORK_PROXY, NETWORK_CLOSED, NETWORK_ERROR, or $null) }`. It logs `http.response` (debug) with the host, the status or code and the duration only. `lib/Api.ps1` is the one file allowed to name a web cmdlet or an HTTP type (`tests/TestMode.Tests.ps1` checks it). `Send-SyncoraSnapshot` retries through `Get-SyncoraRetryDelay` and `Wait-SyncoraRetry`. The tests fake the layer by mocking `Invoke-SyncoraHttp` (and `Wait-SyncoraRetry`); `tests/Token.Tests.ps1` and `tests/Send.Tests.ps1` also drive the real one against the loopback test server.
- **Errors:** `throw (New-SyncoraError -Code 'SERVER_UNREACHABLE' -Exit $SyncoraExit.ServerUnreachable -Message '...')`. Any other exception ends the run with exit 1.
- **Logging:** `Write-SyncoraLog -Event 'snapshot.sent' -Level info -Data @{ received = 10; httpStatus = 201 }`. A new field is added to `$script:SyncoraFieldKinds` in `lib/Log.ps1` with a test.
- **Status:** the token fields (`tokenExpiresAt`, `daysToExpiry`, `state`), the counts and the send fields are whitelisted; return them in the pipeline's `Status`. The entry point adds `nextStep` (`Get-SyncoraNextStep`) to a run that did not succeed, and the token's expiry also when a later step threw. `Read-SyncoraStatus` reads the file back (for `Get-SyncoraStatus.ps1`), and `Get-SyncoraExitMeaning` turns an exit code into its meaning.
- **New files** go in `lib/` and are dot-sourced by the entry point next to the others.
- **Install and schedule:** the task is plain data from `Get-SyncoraTaskDefinition` (`lib/Install.ps1`); `Register-SyncoraScheduledTask` turns it into the ScheduledTasks cmdlets' objects. A new launcher is one branch there and one test. Every Windows-only call (Task Scheduler, the junction, `Unblock-File`, the connector process, `Read-Host`) is a small wrapper the tests mock (`tests/Install.Tests.ps1`); on Windows the same file registers a real task under a unique `\SyncoraTest-<guid>\` folder and reads it back, and creates and switches a real junction.
