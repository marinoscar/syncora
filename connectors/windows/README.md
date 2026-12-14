# Syncora Windows connector

The Syncora Windows connector copies the events of your **Classic Outlook** calendar to your **Syncora server**, which keeps them in sync in a Google Calendar you authorised. It runs on your own Windows PC, as you, every hour, without a window. It reads only what it needs, applies your privacy settings on the PC itself and sends a small, bounded snapshot over HTTPS. It is a set of plain PowerShell scripts: no installer program, no service, no administrator rights, no third-party module.

> [!IMPORTANT]
> **What leaves your PC, and what never does**
>
> | Sent to your Syncora server | Never sent (most of it is never even read) |
> |---|---|
> | Start and end time, all-day, time zone | Attendees, organizer, recipients |
> | Availability (free, tentative, busy, out of office, working elsewhere) | Body, notes, attachments |
> | Private and recurring flags | Meeting links, dial-in numbers, e-mail addresses in a location |
> | An opaque id: a SHA-256 hash, not Outlook's id | Outlook's own ids (`GlobalAppointmentID`, `EntryID`) |
> | The subject, **only if you opt in** (`privacy.subject: "send"`), with e-mail addresses removed | Your personal access token in clear (it is DPAPI-encrypted on disk, sent only to your server) |
> | The location, **only if you opt in** (`privacy.location: "send"`), with links, e-mail addresses, phone numbers and meeting codes removed | Events you exclude by category or subject pattern, and anything outside the window |
>
> By default the connector sends **availability only**: your Google calendar shows "Busy" blocks. Private events stay availability-only unless you change `privacy.privateEvents`. The logs and `status.json` hold counts, codes and timings, never a subject, a location or the token. Before anything is scheduled, [test mode](#test-mode) shows you exactly what would be sent.

**Version:** see [`VERSION`](VERSION). **Status:** the connector is complete (epic #18); running without a window is built on known Windows behaviour and [awaits measurement on a real Windows 11 desktop](#running-without-a-window) (#19).

## Contents

- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Quick start (5 minutes)](#quick-start)
- [Test mode: see exactly what would be sent](#test-mode)
- [Configuration](#configuration) - [every setting](#every-setting), [privacy recipes](#privacy-recipes), [where settings come from](#where-settings-come-from)
- [The personal access token](#the-personal-access-token)
- [Running without a window](#running-without-a-window)
- [Logs and status](#logs-and-status)
- [Exit codes](#exit-codes)
- [Troubleshooting](#troubleshooting)
- [Upgrade, uninstall and removing synced events](#upgrade-uninstall-and-removing-synced-events)
- [Security and privacy details](#security-and-privacy-details)
- [Command reference](#command-reference)
- [FAQ](#faq)
- [For developers](#for-developers)

## How it works

```mermaid
flowchart LR
    subgraph PC["Your Windows PC (runs as you)"]
        O["Classic Outlook<br/>(read over COM)"] --> C["Syncora connector<br/>filters + privacy policy<br/>hashes ids"]
        C -.-> L[("logs + status.json<br/>counts and codes only")]
    end
    C -- "HTTPS, personal access token<br/>POST /api/sources/:id/snapshots" --> S["Syncora server<br/>re-applies the source's policy<br/>reconciles"]
    S -- "Google Calendar API" --> G["Google Calendar<br/>the calendar Syncora created"]
```

Each run is one short process that starts, does its work and exits:

1. **Task Scheduler starts it** 2 minutes after you sign in, then every hour (`-IntervalMinutes`), through `conhost.exe --headless` so no window appears. It runs as you, only while you are signed in (a locked screen counts).
2. **It loads `config.json`** and validates it strictly; a mistake ends the run with exit 2 and a message that names the key.
3. **It makes sure it is the only run** (a second one exits 7) and deletes log files older than `logging.retentionDays`.
4. **It checks the token with your server** (`GET /api/connector/session`): the server answers who you are, when the token expires and which window of days to read. A refused token ends a scheduled run with exit 3, before Outlook is touched.
5. **It reads Classic Outlook**: the calendars you chose, over that window, one entry per occurrence of a recurring event. If Outlook is not running, Windows starts it in the background; the connector never closes it.
6. **It filters and applies your privacy settings on the PC**: excluded categories and subject patterns, all-day and availability filters, then subject and location only if you opted in, cleaned. Ids are hashed.
7. **It builds and validates the snapshot** against the server's contract, and sends it with an idempotency key, retrying network errors, HTTP 5xx and 429.
8. **It records the run** (one JSON line per step in the log, the run in `status.json`) and exits with a code from 0 to 8, which Task Scheduler shows as the **Last Run Result**.

The server then reconciles the snapshot with what it holds and pushes the changes to Google. It deletes an event only after a **complete** snapshot whose window contains it: a run that could not read everything says so (`complete: false`, exit 8), and nothing is deleted because of it.

## Requirements

| | |
|---|---|
| **Windows** | Windows 11, or Windows 10 version 1809 or later (`conhost.exe --headless` exists from 1809). |
| **Outlook** | **Classic Outlook for Windows** (the desktop app), with a profile that opens without asking for a password or a profile choice. **New Outlook is not supported**: it has no interface a program can read (the connector stops with exit 4, `NEW_OUTLOOK`). |
| **PowerShell** | Windows PowerShell 5.1, which every Windows 10 and 11 has. Scheduled runs always use it. PowerShell 7 also works for manual runs. No module to install. |
| **Syncora** | An account on your Syncora server with the contributor (or organization admin) role, an **Outlook Desktop source** (Sources in the web app; its id is a GUID) and a **personal access token** (`/settings/tokens`), which carries `calendar:write`. |
| **Rights** | None special: no administrator rights, and the execution policy is never changed (`-ExecutionPolicy Bypass` applies to one process). |
| **Network** | HTTPS (TLS 1.2 or later) from the PC to your server. The Windows proxy settings are used automatically. |

## Quick start

About five minutes. Everything happens in a normal (not administrator) **PowerShell** window, as the Windows user whose Outlook you want to sync.

> [!IMPORTANT]
> **Before you start, in the Syncora web app** (once per server; the deploy runbook's [first sign-in and setup](../../docs/runbooks/deploy.md#4-first-sign-in-and-setup) has the details):
>
> 1. **Sources > Add**: an Outlook source, for example "Work Outlook". Its policy decides what the server stores (busy-only by default).
> 2. **Settings > Google Calendar > Connect**: without it the connector's snapshots are stored and reconciled, but nothing reaches Google. Syncora creates its own "Syncora - <source>" calendar on the first push and never touches your other events.
> 3. **Settings > Personal access tokens**: create a token for this PC (it is shown once).

**1. Find your source id and the install command.** In the Syncora web app, open **Sources**, choose your Outlook source and look at its **Connector setup** card: the **Windows** tab shows the download link and the exact install command with your server and source id filled in. Keep the token you created at hand (`https://syncora.example.com/settings/tokens`).

**2. Download** `syncora-connector-windows-<version>.zip` and its `.sha256` file from the [latest release](https://github.com/marinoscar/syncora/releases/latest) (the Windows tab links there) into your Downloads folder.

**3. Check the download.** The hash must match the `.sha256` file before you run anything from it:

```powershell
cd $env:USERPROFILE\Downloads
$zip = Get-Item .\syncora-connector-windows-*.zip | Sort-Object LastWriteTime | Select-Object -Last 1
$expected = (Get-Content "$($zip.FullName).sha256").Split(' ')[0]
if ((Get-FileHash $zip.FullName -Algorithm SHA256).Hash -eq $expected) { 'OK: the checksum matches' } else { 'STOP: the checksum does not match; download again' }
```

**4. Unblock and extract it.** `Unblock-File` removes the "downloaded from the internet" mark, so Windows does not warn about every script:

```powershell
Unblock-File $zip.FullName
Expand-Archive $zip.FullName -DestinationPath "$env:USERPROFILE\Downloads\syncora-connector" -Force
cd "$env:USERPROFILE\Downloads\syncora-connector"
```

**5. Install.** Use your server's address and your source id (the Windows tab has this line ready to copy):

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-SyncoraConnector.ps1 -ServerUrl https://syncora.example.com -SourceId 3f2504e0-4f89-11d3-9a0c-0305e82c3301
```

The installer:

1. copies the connector to `%LOCALAPPDATA%\Syncora\Connector\<version>\` and points `%LOCALAPPDATA%\Syncora\Connector\current` at it;
2. creates `%APPDATA%\Syncora\config.json` with your server and source (availability only, the defaults);
3. **asks for the token**: paste it at `Paste a personal access token from https://syncora.example.com/settings/tokens` (the input is hidden). It is checked with the server, then saved encrypted for you alone;
4. **runs test mode once** and shows the table of what would be sent (next section);
5. registers the scheduled task `\Syncora\Connector Sync` and prints a summary.

**6. Read the result.** Success looks like this (abridged; an interactive run also mirrors its log lines on the console):

```text
Syncora: Token saved for Person A on syncora.example.com. It expires on 2027-03-01 (80 day(s)).

Start             End               Title                       Location          Availability       Private  Recurring
----------------  ----------------  --------------------------  ----------------  -----------------  -------  ---------
2026-12-11 09:30  2026-12-11 10:30  (withheld)                  -                 busy               no       yes
...

Syncora connector installed
Version        0.1.0
Program files  C:\Users\persona\AppData\Local\Syncora\Connector\0.1.0
Runs from      C:\Users\persona\AppData\Local\Syncora\Connector\current (junction to 0.1.0)
Config         C:\Users\persona\AppData\Roaming\Syncora\config.json (created)
Test run       exit 0: Success (including test mode)
Task           \Syncora\Connector Sync (Conhost launcher), next run 2026-12-10 15:04
               C:\Windows\System32\conhost.exe --headless "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Users\persona\AppData\Local\Syncora\Connector\current\Invoke-SyncoraSync.ps1" -NonInteractive

Status:    powershell -ExecutionPolicy Bypass -File "C:\Users\persona\AppData\Local\Syncora\Connector\current\Get-SyncoraStatus.ps1"
Uninstall: powershell -ExecutionPolicy Bypass -File "C:\Users\persona\AppData\Local\Syncora\Connector\current\Uninstall-SyncoraConnector.ps1" [-Purge]
```

That's it. The first scheduled run starts about 2 minutes later; within the hour, check it with the status command the installer printed (see [Logs and status](#logs-and-status)), and look at the source in the web app: its snapshot history shows the run, and Google shows the events after the next push.

> [!TIP]
> Want subjects or locations in Google rather than "Busy"? Change `privacy` in `config.json` ([recipes](#privacy-recipes)), run test mode to check, **and** set the source's **Title** (and **Location**) policy in the web app: the server applies the source's policy again and never stores what it excludes.

Other ways to run the installer:

| You want to | Add |
|---|---|
| See every change without making it | `-WhatIf` |
| Run every 30 minutes instead of 60 | `-IntervalMinutes 30` (15 to 1440) |
| Install without the token prompt (save it later with `-SetToken`) | `-SkipToken` |
| Replace a saved token during install | `-SetToken` |
| Skip the test run | `-SkipTest` |
| Install without scheduling (run it yourself) | `-NoSchedule` |
| Use the `Hidden` launcher where endpoint protection blocks `conhost --headless` | `-Launcher Hidden` ([read this first](#running-without-a-window)) |
| Install unattended (no prompt at all) | `-NonInteractive -SkipToken` with `-ServerUrl` and `-SourceId` |

Without `-ServerUrl` or `-SourceId` the installer asks for them (3 attempts). The installer exits 0 on success, 2 for an invalid or missing `-ServerUrl`/`-SourceId`, 1 for anything else.

<details>
<summary><b>Install from the repository instead of a release</b> (to try an unreleased change)</summary>

The release ZIP is the supported way. To run the code on `main` instead, take the `connectors/windows` folder of the repository; the installer copies only what a release contains (never `tests/`, `tools/` or `build/`):

```powershell
cd $env:USERPROFILE\Downloads
Invoke-WebRequest https://github.com/marinoscar/syncora/archive/refs/heads/main.zip -OutFile syncora-main.zip
Expand-Archive .\syncora-main.zip -DestinationPath .\syncora-main -Force
cd .\syncora-main\syncora-main\connectors\windows
Get-ChildItem -Recurse -Filter *.ps1 | Unblock-File
powershell -ExecutionPolicy Bypass -File .\Install-SyncoraConnector.ps1 -ServerUrl https://syncora.example.com -SourceId <source id>
```

There is no checksum to verify for a branch download; prefer a release on any PC you rely on.

</details>

## Test mode

Test mode does everything a real run does on your PC (Outlook, the filters, the privacy policy, building and validating the snapshot) and **prints the result instead of sending it**. It never reads the token and never contacts the server, so it works before you have a token or a source. Run it whenever you change the configuration.

```powershell
$c = "$env:LOCALAPPDATA\Syncora\Connector\current"
powershell -ExecutionPolicy Bypass -File "$c\Invoke-SyncoraSync.ps1" -Test
powershell -ExecutionPolicy Bypass -File "$c\Invoke-SyncoraSync.ps1" -Test -Format Json
powershell -ExecutionPolicy Bypass -File "$c\Invoke-SyncoraSync.ps1" -Test -Format Json -OutFile "$env:TEMP\snapshot.json"
```

(Before installing, run it from the extracted folder with the example configuration: `powershell -ExecutionPolicy Bypass -File .\Invoke-SyncoraSync.ps1 -Test -ConfigPath .\config.example.json`.)

<details>
<summary><b>Sample table</b> (invented events; <code>privacy.subject</code> and <code>privacy.location</code> set to <code>send</code>)</summary>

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

</details>

How to read it:

- **Title and Location** are exactly what would be sent. `(withheld)`: the privacy policy keeps the subject on the PC (the default, and always for a private event); Google shows the source's generic title, "Busy" unless you changed it. `(none)`: the event has no subject. `-`: no location is sent. Long text is cut with `...` to fit a 120-column window (only in the table).
- **Times** are local; an all-day event shows its dates, the end date exclusive (as Outlook and Google store them).
- **Summary**: the window (local and UTC, as sent), the events to send, those filtered out (your filters), duplicates (the same event in two selected calendars, sent once) and invalid ones, the count per calendar (by its index in `outlook.calendars`), per availability, whether the snapshot is **complete** (with the reason when not) and any warning.

Options:

| Option | What it does |
|---|---|
| `-Format Table` | The default: the table and the summary above. |
| `-Format Json` | The exact request body, indented, and nothing else on standard output (pipe it, or redirect it). |
| `-OutFile <path>` | Also writes the JSON to a file (UTF-8 without a byte order mark; the folder must exist). Prefer it to `> file`, which writes UTF-16 in Windows PowerShell 5.1. The file is what `syncora snapshot validate <file>` and `syncora snapshot push --source <id> <file>` read, on any machine. |
| `-Quiet` | No log lines or notes on the console; the table or JSON is still printed. |

<details>
<summary><b>Sample JSON</b> (abridged)</summary>

```json
{
  "version": 1,
  "window": { "start": "2026-03-02T05:00:00Z", "end": "2026-04-08T05:00:00Z" },
  "complete": true,
  "generatedAt": "2026-03-09T17:00:00Z",
  "client": { "name": "SyncoraConnector", "version": "0.1.0" },
  "events": [
    {
      "id": "e9bf89542aff47ac28054702fd7dda07dafa1ce15054e57251947fddd0473d7c",
      "start": "2026-03-10T14:30:00Z",
      "end": "2026-03-10T15:30:00Z",
      "allDay": false,
      "timeZone": "America/New_York",
      "subject": "Team planning",
      "location": "Room 5",
      "availability": "busy",
      "private": false,
      "recurring": true
    },
    {
      "id": "2ada62cc4f8df41bee063d0c39aa7aa56a81a4ae37f285b173d388c7b67979fd",
      "start": "2026-03-11T13:00:00Z",
      "end": "2026-03-11T14:00:00Z",
      "allDay": false,
      "timeZone": "America/New_York",
      "availability": "busy",
      "private": true,
      "recurring": false
    }
  ]
}
```

The second event is private: it has no `subject` and no `location`, whatever `privacy.subject` says. The full contract is [docs/connector-api.md](../../docs/connector-api.md).

</details>

Test mode exits **0** when the snapshot is built and valid, **8** when it is incomplete (still printed, with the reason), **2** for a configuration problem and **4** when Outlook cannot be read. In test mode `window.fromServer` is ignored: the window is `window.pastDays`/`window.futureDays`, and the output says so.

## Configuration

The file is `%APPDATA%\Syncora\config.json` (the installer creates it). Open it with any editor; editors that understand JSON Schema (VS Code, for example) validate it as you type, through its `$schema` line. After a change, run [test mode](#test-mode): the next scheduled run picks the file up on its own.

```powershell
notepad "$env:APPDATA\Syncora\config.json"
```

The validator is **strict**: an unknown key, a wrong type or a value out of range stops the run with exit 2 and a message naming the file, the key and what is expected (never the value you wrote, since filters and calendar names can hold calendar content). Keys you leave out take their defaults, so a small file is fine.

<details>
<summary><b>The file the installer writes</b> (<code>config.example.json</code> with your server and source)</summary>

```json
{
  "$schema": "file:///C:/Users/persona/AppData/Local/Syncora/Connector/current/config.schema.json",
  "version": 1,
  "server": { "url": "https://syncora.example.com", "timeoutSeconds": 60, "retries": 3, "proxy": null },
  "sourceId": "3f2504e0-4f89-11d3-9a0c-0305e82c3301",
  "window": { "fromServer": true, "pastDays": 7, "futureDays": 60 },
  "outlook": { "calendars": ["default"], "includeAllDay": true, "includeAvailability": ["busy", "tentative", "out_of_office", "working_elsewhere", "free"] },
  "privacy": { "subject": "omit", "location": "omit", "privateEvents": "availabilityOnly", "stripLinksFromLocation": true },
  "filters": { "excludeCategories": [], "excludeSubjectPatterns": [] },
  "limits": { "maxEvents": 3000 },
  "logging": { "level": "info", "directory": null, "retentionDays": 14, "maxFileMB": 10, "console": "auto" },
  "token": { "warnDaysBeforeExpiry": 14 }
}
```

</details>

### Every setting

| Key | Type | Default | Allowed values | What it does |
|---|---|---|---|---|
| `$schema` | string | (the installed schema) | any address | Lets editors validate the file. Ignored by the connector. |
| `version` | number | `1` | `1` | The file format. |
| `server.url` | string | none (required) | `https://...`; `http://` only for `localhost`, `127.0.0.1` or `[::1]`; no user name, query or fragment | Your Syncora server. The token is sent only here. |
| `server.timeoutSeconds` | integer | `60` | 5 - 600 | Timeout of one request. |
| `server.retries` | integer | `3` | 0 - 10 | Retries after a network error, HTTP 5xx or 429 (so up to `retries + 1` attempts). |
| `server.proxy` | string or `null` | `null` | `http://...` or `https://...` | A proxy to use instead of the Windows proxy settings (your Windows credentials are sent to it). |
| `sourceId` | string | none (required) | a GUID; the all-zero GUID means "not set" | The Outlook source in the web app (Sources, the source, Connector setup). |
| `window.fromServer` | boolean | `true` | `true`, `false` | `true`: read the window the server asks for (the source's **Past days** and **Future days** in the web app), falling back to `pastDays`/`futureDays` if the server gives none. `false`: always use `pastDays`/`futureDays`. Test mode always uses them. |
| `window.pastDays` | integer | `7` | 0 - 365 | Days before today to read (from local midnight). |
| `window.futureDays` | integer | `60` | 1 - 365; `pastDays + futureDays` at most 400 | Days after today to read. |
| `outlook.calendars` | array of strings | `["default"]` | 1 - 50 unique names | Which calendars to read: `"default"` (your default calendar); a folder path starting with `\\`, such as `\\Mailbox - Person A\Calendar\Team` (write each `\` twice in JSON); or the display name of another mailbox or data file in your profile (its default calendar). Names ignore case. A calendar that is not found makes the snapshot incomplete (exit 8). |
| `outlook.includeAllDay` | boolean | `true` | `true`, `false` | `false` leaves all-day events out. |
| `outlook.includeAvailability` | array of strings | all five | `free`, `tentative`, `busy`, `out_of_office`, `working_elsewhere` (1 - 5, unique) | Only events with these availabilities are sent. An unknown availability counts as `busy`. |
| `privacy.subject` | string | `"omit"` | `omit`, `send` | `send` is the opt-in to send subjects (e-mail addresses removed, at most 250 characters). |
| `privacy.location` | string | `"omit"` | `omit`, `send` | `send` is the opt-in to send locations (cleaned, see below). |
| `privacy.privateEvents` | string | `"availabilityOnly"` | `availabilityOnly`, `applyPolicy` | A private or confidential event: availability only (never subject or location), or the same policy as other events. |
| `privacy.stripLinksFromLocation` | boolean | `true` | `true`, `false` | With `location: send`: remove meeting links, e-mail addresses, phone numbers and meeting words or codes (at most 200 characters). `false` sends the location only trimmed (at most 500). |
| `filters.excludeCategories` | array of strings | `[]` | up to 100 names, 1 - 255 characters | Events with any of these Outlook categories are never sent (exact names, ignoring case). |
| `filters.excludeSubjectPatterns` | array of strings | `[]` | up to 100 .NET regular expressions, 1 - 500 characters | Events whose subject matches are never sent. Matched on the PC, ignoring case, also when subjects are not sent; a pattern that takes over 100 ms on a subject excludes that event (the safe side). |
| `limits.maxEvents` | integer | `3000` | 1 - 3000 | At most this many events per run; past it the snapshot is incomplete (exit 8). |
| `logging.level` | string | `"info"` | `debug`, `info`, `warn`, `error` | The lowest level written to the log (`run.start` and `run.end` are always written). |
| `logging.directory` | string or `null` | `null` | an absolute path; `%VARIABLES%` are expanded | Where the logs go; `null` means `%LOCALAPPDATA%\Syncora\logs`. |
| `logging.retentionDays` | integer | `14` | 1 - 365 | Log files older than this are deleted at the start of a run. |
| `logging.maxFileMB` | integer | `10` | 1 - 100 | A day's file rolls over to `.1`, `.2`, ... at this size. |
| `logging.console` | string | `"auto"` | `auto`, `always`, `never` | Mirror log lines on the console: `auto` only in an interactive window. |
| `token.warnDaysBeforeExpiry` | integer | `14` | 0 - 90 | Warn this many days before the token expires; `0` turns the warning off. |

### Privacy recipes

Each recipe below is a complete, valid `config.json` (keys you leave out keep their defaults). To apply one to your installed file, change only the keys it shows. Then run test mode. Remember that the server also applies the **source's** policy in the web app (**Title**, **Location**, **Private events**): to see subjects or locations in Google, allow them on both sides.

**Busy only** (the default): Google shows a "Busy" block (or the source's generic title) for every event.

```json
{
  "server": { "url": "https://syncora.example.com" },
  "sourceId": "3f2504e0-4f89-11d3-9a0c-0305e82c3301",
  "privacy": { "subject": "omit", "location": "omit", "privateEvents": "availabilityOnly" }
}
```

**Subjects but no locations:**

```json
{
  "server": { "url": "https://syncora.example.com" },
  "sourceId": "3f2504e0-4f89-11d3-9a0c-0305e82c3301",
  "privacy": { "subject": "send", "location": "omit" }
}
```

**Subjects and cleaned locations** ("Room 5; https://meet.example.com/abc; +1 555 0100" becomes "Room 5"):

```json
{
  "server": { "url": "https://syncora.example.com" },
  "sourceId": "3f2504e0-4f89-11d3-9a0c-0305e82c3301",
  "privacy": { "subject": "send", "location": "send", "stripLinksFromLocation": true }
}
```

**Exclude a category** (anything you tag Personal or Family in Outlook stays off Google entirely):

```json
{
  "server": { "url": "https://syncora.example.com" },
  "sourceId": "3f2504e0-4f89-11d3-9a0c-0305e82c3301",
  "filters": { "excludeCategories": ["Personal", "Family"] }
}
```

**Exclude by subject pattern** (subjects starting with "Lunch", containing "dentist" or "doctor", or starting with "[private]"; works even when subjects are not sent; in JSON write each `\` twice):

```json
{
  "server": { "url": "https://syncora.example.com" },
  "sourceId": "3f2504e0-4f89-11d3-9a0c-0305e82c3301",
  "filters": { "excludeSubjectPatterns": ["^Lunch\\b", "dentist|doctor", "^\\[private\\]"] }
}
```

**Several calendars** (your default calendar, a team calendar folder and the default calendar of a shared mailbox in your profile):

```json
{
  "server": { "url": "https://syncora.example.com" },
  "sourceId": "3f2504e0-4f89-11d3-9a0c-0305e82c3301",
  "outlook": { "calendars": ["default", "\\\\Mailbox - Person A\\Calendar\\Team", "Org Alpha Shared"] }
}
```

The test-mode summary counts events per calendar, so you see at once whether each one was found. An event that appears in two of them is sent once.

**Only time you are really away** (no all-day events, no free or tentative time):

```json
{
  "server": { "url": "https://syncora.example.com" },
  "sourceId": "3f2504e0-4f89-11d3-9a0c-0305e82c3301",
  "outlook": { "includeAllDay": false, "includeAvailability": ["busy", "out_of_office"] }
}
```

**Use the server's window** (the default): the window is the source's **Past days** and **Future days** in the web app, so you change it in one place for every connector. To fix the window on this PC instead:

```json
{
  "server": { "url": "https://syncora.example.com" },
  "sourceId": "3f2504e0-4f89-11d3-9a0c-0305e82c3301",
  "window": { "fromServer": false, "pastDays": 14, "futureDays": 90 }
}
```

> [!NOTE]
> Deletion follows the window you send: after a complete snapshot, the server removes the source's events **inside that window** that the snapshot no longer contains, and leaves events outside it alone. With the server's window, the web app is the one place to change it.

### Where settings come from

From strongest to weakest:

1. **Parameters**: `-ConfigPath <file>` (which file to read) and `-LogLevel debug|info|warn|error`.
2. **Environment variables** (user or system): `SYNCORA_CONFIG` (the file, when `-ConfigPath` is not given), `SYNCORA_SERVER_URL` (`server.url`), `SYNCORA_SOURCE_ID` (`sourceId`), `SYNCORA_LOG_LEVEL` (`logging.level`).
3. **The file**: `%APPDATA%\Syncora\config.json`.
4. **The defaults** in the table above.

`server.url` and `sourceId` are required for a sync run and `-SetToken`, not for `-Test` or `-ResetToken`.

## The personal access token

The connector signs in to your server with a **personal access token** (`pat_...`) that carries `calendar:write` (the contributor and organization admin roles have it). Create one in the web app at `https://syncora.example.com/settings/tokens`. Give it an expiry you are happy to renew.

**First run.** The installer asks for it. To save or replace it later, run this in a PowerShell window, as the Windows user the task runs as:

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Syncora\Connector\current\Invoke-SyncoraSync.ps1" -SetToken
```

Paste the token at `Paste a personal access token from https://syncora.example.com/settings/tokens` (the input is hidden). It must start with `pat_`; the connector checks it with the server before saving it, and prints whose it is and when it expires. You have 3 attempts (then exit 3). A normal run in a console window also asks when no valid token is saved.

**Where it is stored.** `%LOCALAPPDATA%\Syncora\credential.xml`, encrypted with Windows **DPAPI** for your Windows account: **only you, on this PC, can decrypt it**. Another account, an administrator reading the file or a copy of the file on another PC gets nothing usable, and the file's permissions are reduced to you alone. (An administrator resetting your Windows password also makes it unreadable; the connector then asks again.) The file also holds when it was saved, the server's host name and the token's last known expiry. The token is never written to `config.json`, an environment variable, a log, `status.json` or an error message, and it is never sent to a server other than the one it was saved for (`TOKEN_SERVER_CHANGED`).

**Renewal.** Every run checks the token first. When it expires within `token.warnDaysBeforeExpiry` days (14 by default), the log has a `token.expiring` warning, `status.json` and `Get-SyncoraStatus.ps1` show the date, and a run in a console window says so. Create a new token in the web app and run `-SetToken`: it replaces the saved one. Then revoke the old token.

**Revocation.** Revoke a token in the web app (`/settings/tokens`), for example when the PC is lost or given away. The next run is refused (HTTP 401).

**Without a valid token, a scheduled run never prompts.** It logs `TOKEN_REQUIRED` (no token), `TOKEN_REJECTED` (refused: invalid, expired or revoked) or `TOKEN_EXPIRED`, writes `state: "token_required"` and `nextStep: "run_set_token"` to `status.json` and **exits 3 before Outlook is read**. Run `-SetToken` in a console to fix it. If the server cannot be reached, the run exits 5 and **keeps** the token; the next run tries again.

**Delete it:** `-ResetToken` (add `-WhatIf` to see what it would do). Uninstalling with `-Purge` deletes it too.

## Running without a window

> [!WARNING]
> **Awaiting verification on a real Windows 11 desktop (issue #19).** This section follows known Windows behaviour and the decision record [docs/decisions/connector-windowless-run.md](../../docs/decisions/connector-windowless-run.md). The commands below are what the installer registers, but they have not yet been measured on the owner's Windows 11 machine (window, unlocked and locked; Outlook; DPAPI; endpoint protection). If you want to measure it yourself, the probe kit is in [tools/spike/](tools/spike/README.md); please post the result to #19.

**Why `powershell.exe -WindowStyle Hidden` alone flashes.** `powershell.exe` is a console program, so Windows creates its console window **before** PowerShell starts and reads `-WindowStyle Hidden`; the window then disappears, but you see it flash at every run (and with Windows Terminal as the default terminal, a terminal window can open instead).

**What the task's "Hidden" checkbox does, and does not.** It only hides the **task** in Task Scheduler's list. It has nothing to do with windows, so the connector's task leaves it off.

**What "Run whether user is logged on or not" would do.** It runs the task outside your desktop session: no window, but also no Outlook (Microsoft does not support Outlook automation from a non-interactive session) and, without a stored password, no DPAPI token. So the task runs **only when you are logged on**.

**The chosen approach: `conhost.exe --headless`.** `conhost.exe` is Windows' console host. Started with `--headless`, it creates the console session **without a window**, and PowerShell inherits it. Started explicitly, it also bypasses the "default terminal" setting. The task runs as you, in your session, so it reaches Outlook and your token. `--headless` is undocumented; it exists on Windows 10 1809 and later and on Windows 11.

The command line the installer registers (with your paths):

```text
Program:   C:\Windows\System32\conhost.exe
Arguments: --headless "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Users\<you>\AppData\Local\Syncora\Connector\current\Invoke-SyncoraSync.ps1" -NonInteractive
Start in:  C:\Users\<you>\AppData\Local\Syncora\Connector\current
```

`-NonInteractive` appears twice on purpose: the first is PowerShell's (never prompt), the second is the connector's (never ask for a token: exit 3 instead; under `conhost --headless` the session still looks interactive). The task runs from `current`, a junction that every upgrade moves, so the task never needs editing after an upgrade.

### (a) The installer (recommended)

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-SyncoraConnector.ps1 -ServerUrl https://syncora.example.com -SourceId 3f2504e0-4f89-11d3-9a0c-0305e82c3301
```

It registers `\Syncora\Connector Sync` with everything below: at log on + 2 minutes, then every 60 minutes with no end; only when you are logged on; not elevated; never a second instance (`IgnoreNew`); stopped after 15 minutes; started as soon as possible after a missed start; also on battery. Re-running the installer rewrites the task. The remaining options are for people who want to do it by hand; they assume the connector files are installed in `current` (for example with `-NoSchedule`).

### (b) `Register-ScheduledTask`, by hand

The same task as the installer's, in a normal PowerShell window:

```powershell
$current = "$env:LOCALAPPDATA\Syncora\Connector\current"
$powershell = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name

$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" `
  -Argument "--headless `"$powershell`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$current\Invoke-SyncoraSync.ps1`" -NonInteractive" `
  -WorkingDirectory $current

$atLogOn = New-ScheduledTaskTrigger -AtLogOn -User $user
$atLogOn.Delay = 'PT2M'
$hourly = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(2) -RepetitionInterval (New-TimeSpan -Minutes 60)

$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 15) `
  -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited

Register-ScheduledTask -TaskPath '\Syncora\' -TaskName 'Connector Sync' -Action $action -Trigger $atLogOn, $hourly `
  -Settings $settings -Principal $principal -Description 'Syncora connector' -Force
```

Leaving out `-RepetitionDuration` makes the repetition run forever. Check it with `Get-ScheduledTask -TaskPath '\Syncora\' | Format-List TaskName, State, Actions`.

### (c) `schtasks /create`, by hand

`schtasks` can create only one trigger and a few settings, and its `/TR` value is limited to **261 characters**. This line fits for user names up to about 50 characters because it names `powershell.exe` without its folder (it is on the system `PATH`) and points at `current`. Paste it into **Command Prompt** (`cmd.exe`), which expands `%SystemRoot%` and `%LOCALAPPDATA%` and passes the `\"` inside `/TR` to Task Scheduler as plain quotes:

```bat
schtasks /Create /F /TN "Syncora\Connector Sync" /SC MINUTE /MO 60 /IT /RL LIMITED /TR "%SystemRoot%\System32\conhost.exe --headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"%LOCALAPPDATA%\Syncora\Connector\current\Invoke-SyncoraSync.ps1\" -NonInteractive"
```

From a **PowerShell** window, put `--%` (stop parsing) after `schtasks` so PowerShell passes the rest unchanged (it still expands `%VAR%`):

```powershell
schtasks --% /Create /F /TN "Syncora\Connector Sync" /SC MINUTE /MO 60 /IT /RL LIMITED /TR "%SystemRoot%\System32\conhost.exe --headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"%LOCALAPPDATA%\Syncora\Connector\current\Invoke-SyncoraSync.ps1\" -NonInteractive"
```

`/IT` runs it only when you are logged on and `/RL LIMITED` not elevated. What `schtasks` cannot set: the at-logon trigger, the "Start in" folder (the connector does not need it), "do not start a new instance" (the connector's own lock exits 7 anyway) and the battery settings: **a task `schtasks` creates does not start on battery**. Fix the settings afterwards in PowerShell:

```powershell
Set-ScheduledTask -TaskPath '\Syncora\' -TaskName 'Connector Sync' -Settings (New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 15) -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries)
```

Check it with `schtasks /Query /TN "Syncora\Connector Sync" /V /FO LIST`.

### (d) The Task Scheduler window

1. Press **Win+R**, type `taskschd.msc`, Enter.
2. Right-click **Task Scheduler Library**, **New Folder...**, name it `Syncora`. Select the folder.
3. **Action** menu, **Create Task...** (not "Create Basic Task").
4. **General**: Name `Connector Sync`. Leave **Run only when user is logged on** selected. Leave **Run with highest privileges** and **Hidden** unticked.
5. **Triggers**, **New...**: Begin the task **At log on**, **Specific user** (you), tick **Delay task for** and type `2 minutes`. OK.
6. **Triggers**, **New...** again: **One time**, a start a few minutes from now; tick **Repeat task every** `1 hour` **for a duration of** `Indefinitely`. OK.
7. **Actions**, **New...**: **Start a program**.
   - Program/script: `C:\Windows\System32\conhost.exe`
   - Add arguments: `--headless "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Users\<you>\AppData\Local\Syncora\Connector\current\Invoke-SyncoraSync.ps1" -NonInteractive`
   - Start in: `C:\Users\<you>\AppData\Local\Syncora\Connector\current` (no quotes)

   Replace `<you>` with your user folder's name (`echo $env:LOCALAPPDATA` shows the path).
8. **Conditions**: untick **Start the task only if the computer is on AC power**.
9. **Settings**: tick **Run task as soon as possible after a scheduled start is missed**; tick **Stop the task if it runs longer than** and type `15 minutes`; **If the task is already running**: **Do not start a new instance**. OK.

### (e) A one-off hidden run

Run the installed task now (exactly what the schedule runs):

```powershell
Start-ScheduledTask -TaskPath '\Syncora\' -TaskName 'Connector Sync'
```

Or start the same command line yourself, hidden, and wait for its exit code:

```powershell
$current = "$env:LOCALAPPDATA\Syncora\Connector\current"
$p = Start-Process -FilePath "$env:SystemRoot\System32\conhost.exe" -Wait -PassThru -ArgumentList (
  "--headless `"$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$current\Invoke-SyncoraSync.ps1`" -NonInteractive")
"Exit code: $($p.ExitCode)"
```

### When endpoint protection blocks `conhost --headless`

Some endpoint protection (EDR) rules flag `conhost --headless` because malware uses it too. If yours does (the task's **Last Run Result** is not a connector code, or you get an alert), reinstall with the `Hidden` launcher:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-SyncoraConnector.ps1 -Launcher Hidden
```

Its task runs `powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "...\current\Invoke-SyncoraSync.ps1" -NonInteractive` directly. It works everywhere, but **a console window flashes at each run**. A small signed launcher without a window is the planned fallback (see the decision record). Running the installer again without `-Launcher` switches back to `Conhost`.

## Logs and status

| What | Where |
|---|---|
| Logs | `%LOCALAPPDATA%\Syncora\logs\connector-YYYY-MM-DD.jsonl` (one file per day; `connector-YYYY-MM-DD.1.jsonl`, `.2`, ... past `logging.maxFileMB`; deleted after `logging.retentionDays`) |
| Run status | `%LOCALAPPDATA%\Syncora\status.json` |
| Configuration | `%APPDATA%\Syncora\config.json` |
| Token | `%LOCALAPPDATA%\Syncora\credential.xml` (encrypted) |

### The log format

One JSON object per line. Every line has `ts` (UTC), `level`, `runId` (one GUID per run), `event`, `connectorVersion` and `psVersion`, then only fields from a fixed list of content-free kinds: counts, codes, GUIDs, timestamps, the server's host name. A value of the wrong kind is written as `"<redacted>"`, and an unexpected field is dropped and counted in `droppedFields`. An unexpected error is logged by its .NET type and HResult, never its message. A successful scheduled run looks like this:

```json
{"ts":"2026-12-10T21:04:16.338Z","level":"info","runId":"5b0e8d3c-2f4a-4c61-9d7e-0a1b2c3d4e5f","event":"run.start","connectorVersion":"0.1.0","psVersion":"5.1.26100.2161","mode":"sync"}
{"ts":"2026-12-10T21:04:16.441Z","level":"info","runId":"5b0e8d3c-2f4a-4c61-9d7e-0a1b2c3d4e5f","event":"token.valid","connectorVersion":"0.1.0","psVersion":"5.1.26100.2161","daysToExpiry":80,"tokenExpiresAt":"2027-03-01T00:00:00.000Z"}
{"ts":"2026-12-10T21:04:16.467Z","level":"info","runId":"5b0e8d3c-2f4a-4c61-9d7e-0a1b2c3d4e5f","event":"window.selected","connectorVersion":"0.1.0","psVersion":"5.1.26100.2161","windowEnd":"2027-02-09T00:00:00Z","windowSource":"server","windowStart":"2026-12-03T00:00:00Z"}
{"ts":"2026-12-10T21:04:16.473Z","level":"info","runId":"5b0e8d3c-2f4a-4c61-9d7e-0a1b2c3d4e5f","event":"snapshot.built","connectorVersion":"0.1.0","psVersion":"5.1.26100.2161","calendars":1,"complete":true,"duplicates":0,"events":42,"filtered":3,"invalid":0,"windowEnd":"2027-02-09T00:00:00Z","windowStart":"2026-12-03T00:00:00Z"}
{"ts":"2026-12-10T21:04:16.485Z","level":"info","runId":"5b0e8d3c-2f4a-4c61-9d7e-0a1b2c3d4e5f","event":"snapshot.sent","connectorVersion":"0.1.0","psVersion":"5.1.26100.2161","added":2,"attempts":1,"complete":true,"deleted":0,"durationMs":412,"httpStatus":201,"idempotencyKey":"5b0e8d3c-2f4a-4c61-9d7e-0a1b2c3d4e5f","pushJobId":"0a9b8c7d-6e5f-4a3b-9c2d-1e0f2a3b4c5d","pushQueued":true,"received":42,"snapshotId":"9f1c2d3e-4b5a-4c6d-8e7f-001122334455","status":"applied","unchanged":39,"updated":1}
{"ts":"2026-12-10T21:04:16.503Z","level":"info","runId":"5b0e8d3c-2f4a-4c61-9d7e-0a1b2c3d4e5f","event":"run.end","connectorVersion":"0.1.0","psVersion":"5.1.26100.2161","code":"OK","durationMs":2875,"exitCode":0,"mode":"sync"}
```

<details>
<summary><b>The events you can see</b></summary>

| Event | Level | When |
|---|---|---|
| `run.start`, `run.end` | always | Every run; `run.end` has `exitCode`, `code` and `durationMs`. |
| `run.error` | error | A run ended by an error (`code`, `exitCode`; `errorType` and `hresult` for an unexpected one). |
| `run.in_progress` | warn | Another run held the lock (exit 7). |
| `config.loaded`, `log.retention`, `http.response`, `token.envelope` | debug | Details, with `logging.level: "debug"`. |
| `token.valid`, `token.expiring` | info, warn | The token was accepted; it expires within `token.warnDaysBeforeExpiry` days. |
| `token.required`, `token.rejected`, `token.unreadable`, `token.server_changed` | error, warn | No usable token (see [the token](#the-personal-access-token)). |
| `token.prompt`, `token.saved`, `token.reset` | info, warn | `-SetToken` and `-ResetToken`. |
| `session.failed` | error | The start-up check with the server failed (`httpStatus`, or a network `code`). |
| `window.selected` | info, warn | Which window was read (`windowSource`: `server` or `local`). |
| `outlook.unavailable`, `outlook.calendar`, `outlook.limit` | error, warn | Outlook could not be read; a calendar was not found or failed (by its index); `limits.maxEvents` was reached. |
| `snapshot.built` | info | The counts read from Outlook. |
| `snapshot.capped` | warn | More events than the server accepts; the extra were left out and the snapshot sent as incomplete. |
| `snapshot.retry` | warn | A retry after a network error, 5xx or 429 (`attempt`, `waitMs`). |
| `snapshot.sent` | info | The server's answer: `status` (`applied` or `replayed`), `received`, `added`, `updated`, `deleted`, `unchanged`, `pushQueued`. |
| `snapshot.unreachable`, `snapshot.refused`, `snapshot.invalid` | error | Exit 5, 6 and a connector bug (exit 1). `snapshot.refused` has the server's error `serverCode`, never its message. |
| `snapshot.skipped` | info | `-WhatIf`: built, not sent. |
| `test.output`, `test.outfile` | info, error | Test mode: format and counts; the `-OutFile` could not be written. |

</details>

Read the logs in PowerShell:

```powershell
$logs = "$env:LOCALAPPDATA\Syncora\logs"
# Today's lines as a table
Get-Content "$logs\connector-$(Get-Date -Format yyyy-MM-dd).jsonl" | ForEach-Object { ConvertFrom-Json $_ } | Format-Table ts, level, event, code, exitCode -AutoSize
# Every warning and error of the last files
Get-ChildItem $logs -Filter 'connector-*.jsonl' | Sort-Object LastWriteTime | Select-Object -Last 3 |
  Get-Content | ForEach-Object { ConvertFrom-Json $_ } | Where-Object level -in 'warn', 'error' | Format-Table ts, level, event, code -AutoSize
# The end of every run: when, exit code, code, duration
Get-Content "$logs\connector-*.jsonl" | ForEach-Object { ConvertFrom-Json $_ } | Where-Object event -eq 'run.end' | Format-Table ts, mode, exitCode, code, durationMs
```

### `Get-SyncoraStatus.ps1`

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Syncora\Connector\current\Get-SyncoraStatus.ps1" -History
```

```text
Syncora connector status

Installed     0.1.0 (C:\Users\persona\AppData\Local\Syncora\Connector\0.1.0)
Config        C:\Users\persona\AppData\Roaming\Syncora\config.json
Logs          C:\Users\persona\AppData\Local\Syncora\logs

Last run      2026-12-10 15:02 (sync)
Result        exit 0, OK: Success (including test mode)
Counts        events 42, filtered 3, received 42, added 2, updated 1, deleted 0, unchanged 39, complete true
Last success  2026-12-10 15:02

Token         saved, expires 2027-03-01 00:00 (80 day(s))

Task          \Syncora\Connector Sync: Ready
Task last run 2026-12-10 15:02
Task result   0x00000000 = Connector exit 0: Success (including test mode)
Next run      2026-12-10 16:02

Last problems in the log (newest first):
  2026-12-09 08:14  error snapshot.unreachable SERVER_UNREACHABLE

Last 3 run(s), newest first:
  Started           Mode         Exit  Code                    Events        Ms
  2026-12-10 15:02  sync            0  OK                          42      2875
  2026-12-10 14:02  sync            0  OK                          41      2410
  2026-12-09 08:14  sync            5  SERVER_UNREACHABLE          41     95211
```

It shows the installed version, the last run (its exit code, meaning, counts and, after a failure, the **next step** in words), the last success, the token's expiry, the task's state, last run, **Last Run Result** with its meaning and next run, and the last 5 warnings and errors in the log (time, level, event and code only). `-Json` prints the same as one JSON object (for scripts); `-History` adds the last 20 runs. It reads nothing from Outlook and needs no token.

### `status.json`

`{ "version": 1, "lastRun": {...}, "lastSuccessAt": "...", "history": [ ...the last 20 runs, newest first... ] }`. Each run has:

| Field | Meaning |
|---|---|
| `runId`, `startedAt`, `endedAt`, `durationMs` | The run (UTC). |
| `mode` | `sync`, `test`, `set_token` or `reset_token`. |
| `exitCode`, `code` | The [exit code](#exit-codes) and the code behind it (`OK`, `TOKEN_REQUIRED`, `SERVER_UNREACHABLE`, ...). |
| `connectorVersion`, `psVersion` | What ran it. |
| `events`, `filtered`, `calendars`, `complete`, `windowStart`, `windowEnd` | What was read. |
| `status`, `received`, `added`, `updated`, `deleted`, `unchanged`, `pushQueued`, `attempts`, `snapshotId` | The server's answer, after sending. |
| `tokenExpiresAt`, `daysToExpiry` | The token's expiry, when the server gave it. |
| `state` | `token_required` when a new token is needed. |
| `httpStatus`, `serverCode` | A refusal's HTTP status and the server's error code. |
| `nextStep` | After a run that did not succeed: `run_set_token`, `check_network`, `check_config`, `open_outlook`, `use_classic_outlook`, `contact_admin`, `wait` or `see_log`. |

## Exit codes

Every run ends with one of these codes. The scheduled task's **Last Run Result** is the same number (`0x00000003` is exit 3).

| Code | Meaning | What to do |
|---|---|---|
| **0** | Success (test mode too). | Nothing. |
| **1** | Unexpected error (`UNEXPECTED`, or a connector bug such as `SNAPSHOT_INVALID`). | Look at `run.error` in the log (type and HResult) and report it. |
| **2** | Configuration invalid or missing (`CONFIG_MISSING`, `CONFIG_INVALID`, `SOURCE_NOT_CONFIGURED`, `USAGE_INVALID`). | Run test mode in a window: the message names the key. See [Configuration](#configuration). |
| **3** | Token missing, invalid, revoked or expired (`TOKEN_REQUIRED`, `TOKEN_REJECTED`, `TOKEN_EXPIRED`). | Run `-SetToken` with a new token. Nothing was read or sent. |
| **4** | Outlook unavailable (`OUTLOOK_NOT_INSTALLED`, `NEW_OUTLOOK`, `NO_PROFILE`, `COM_ERROR`). | See [Troubleshooting](#troubleshooting). |
| **5** | Server unreachable after the retries (network, HTTP 5xx, 429; `SERVER_UNREACHABLE`). | Check the network, the proxy and that the server is up. Nothing is lost: the next run sends a fresh snapshot. |
| **6** | Refused by the server, not retried (`TOKEN_FORBIDDEN` 403, `SOURCE_NOT_FOUND` 404, `SNAPSHOT_TOO_LARGE` 413, `SNAPSHOT_REFUSED` 400 or other 4xx, `SESSION_REFUSED`). | 403: a token with `calendar:write`. 404: check `sourceId`. 413: a smaller window or fewer calendars. Otherwise update the connector or ask your administrator. |
| **7** | Another run is in progress (`RUN_IN_PROGRESS`). | Nothing; this one stopped at once. |
| **8** | Partial: a calendar was missing or unreadable, an item could not be read, or there were too many events; the snapshot was sent (or, in test mode, built) as incomplete. **Nothing is deleted on the server.** | Check `outlook.calendars` with test mode (the summary says which calendar), or narrow the window. |

## Troubleshooting

Start with `Get-SyncoraStatus.ps1`: its **Next step** line says what to do after a failed run. Then find the symptom below.

<details>
<summary><b>Exit 3, "token required", <code>state: token_required</code></b></summary>

The saved token is missing, was refused (revoked or expired), was saved by another Windows user or for another server, or the file is damaged. A scheduled run never asks; run `-SetToken` in a window, as the user the task runs as, with a new token from `/settings/tokens`. If `-SetToken` itself refuses the token: check you copied all of it (it starts with `pat_`) and that it was created on the same server as `server.url`.

</details>

<details>
<summary><b>Exit 4, <code>NEW_OUTLOOK</code>: "New Outlook is the Outlook in use"</b></summary>

New Outlook has no interface a program can read. Open Outlook and turn the **New Outlook** toggle off (top right), so Classic Outlook is used again, then run test mode. The connector checks `HKCU\Software\Microsoft\Office\16.0\Outlook\Preferences\UseNewOutlook`.

</details>

<details>
<summary><b>Exit 4, <code>OUTLOOK_NOT_INSTALLED</code> or <code>NO_PROFILE</code></b></summary>

`OUTLOOK_NOT_INSTALLED`: Classic Outlook is not installed for this Windows user (only New Outlook, or none). `NO_PROFILE`: Outlook could not open a profile without help: open Classic Outlook once, finish setting up the account, and make sure it starts without asking for a password or a profile. `COM_ERROR`: anything else; the log has the HResult. Try again with Outlook open.

</details>

<details>
<summary><b>Exit 5, the server cannot be reached; proxies</b></summary>

Open `https://syncora.example.com` in a browser on the same PC. The connector uses the Windows proxy settings with your Windows credentials; if your network needs another proxy, set `server.proxy`. `session.failed` or `snapshot.unreachable` in the log has the HTTP status or a network code (`NETWORK_DNS`, `NETWORK_CONNECT`, `NETWORK_TLS`, `NETWORK_PROXY`, `NETWORK_TIMEOUT`, ...). TLS 1.2 or later is required. A server in maintenance answers 503, which also counts as unreachable. The saved token is kept; the next run tries again.

</details>

<details>
<summary><b>Exit 6, refused (400, 403, 404, 413)</b></summary>

- `TOKEN_FORBIDDEN` (403): the token lacks `calendar:write`. Create it as a user with the contributor or organization admin role.
- `SOURCE_NOT_FOUND` (404): `sourceId` is wrong, the source was deleted or it belongs to another user. Copy the id from the source's Connector setup card.
- `SNAPSHOT_TOO_LARGE` (413): the request is over 2 MiB. Narrow `window.pastDays`/`futureDays` (or the source's window), choose fewer calendars or lower `limits.maxEvents`.
- `SNAPSHOT_REFUSED` (400 or another status): the log has the server's `serverCode` (such as `INVALID_SNAPSHOT`) and how many `issues`. Usually a connector older than the server: update it.

</details>

<details>
<summary><b>Exit 7, or Last Run Result <code>0x8004131F</code>: already running</b></summary>

A run was still going when the next started; it is skipped. Nothing to do. If it happens at every run, a run hangs (Outlook busy, a slow network): the task stops a run after 15 minutes.

</details>

<details>
<summary><b>Exit 8, partial</b></summary>

The snapshot was incomplete: a calendar in `outlook.calendars` was not found or failed (`outlook.calendar` in the log, by index), an item could not be read, or `limits.maxEvents` or the server's limit was reached. New and changed events were applied; nothing was deleted. Run test mode: the summary names the calendar and the reason.

</details>

<details>
<summary><b>The task's Last Run Result is a hex code, not 0-8</b></summary>

A connector exit code shows as `0x00000000` to `0x00000008`. Anything else comes from Windows or Task Scheduler (`Get-SyncoraStatus.ps1` explains these):

| Result | Meaning |
|---|---|
| `0x00041301` | The task is running now. |
| `0x00041303` | The task has not run yet. |
| `0x00041306` | The last run was stopped before it ended (the 15-minute limit, or you stopped it). |
| `0x8004131F` | An instance was already running, so this start was skipped. |
| `0x800710E0` | Refused: a policy, or you were not logged on. |
| `0x800704DD` | You were not logged on (the task runs only while you are signed in). |
| `0x80070002`, `0x80070003`, `0x8007010B`, `0xFFFD0000` | A file or folder is missing (the connector folder, or "Start in"): run the installer again. |
| `0xC000013A` | The program was stopped (the session ended). |

Any other code with no run in the connector's log (no `run.start` at that time) means PowerShell did not start: endpoint protection may be blocking `conhost --headless` (see [the Hidden launcher](#when-endpoint-protection-blocks-conhost---headless)).

</details>

<details>
<summary><b>"Running scripts is disabled on this system"</b></summary>

You ran a script directly (`.\Install-SyncoraConnector.ps1`) and the execution policy forbids it. Start it as this guide does: `powershell -ExecutionPolicy Bypass -File .\Install-SyncoraConnector.ps1 ...`. That changes nothing on the machine; it applies to that one process. The scheduled task does the same. If a group policy forces the execution policy (`Get-ExecutionPolicy -List` shows `MachinePolicy` or `UserPolicy`), `-ExecutionPolicy Bypass` cannot override it: ask your administrator, or use a release whose scripts are signed.

</details>

<details>
<summary><b>Security warnings for downloaded scripts (Mark of the Web)</b></summary>

Windows marks files downloaded from the internet; extracting a marked ZIP marks every file in it, and PowerShell may then warn or refuse. Run `Unblock-File` on the ZIP **before** extracting it (Quick start, step 4), or right-click the ZIP, **Properties**, tick **Unblock**. The installer also unblocks the files it installs.

</details>

<details>
<summary><b>A computer in another language or region</b></summary>

Nothing to set: the connector reads Outlook with your own date format, enforces the exact window itself on UTC times, splits categories on both `,` and `;`, and prints test mode in a fixed `yyyy-MM-dd HH:mm` format. If test mode misses events you expect near the start or end of the window, report it with the summary (no event content needed).

</details>

<details>
<summary><b>Nothing happens: no run in the log</b></summary>

Check the task: `Get-ScheduledTask -TaskPath '\Syncora\' | Get-ScheduledTaskInfo`. The task runs only while you are signed in; a missed start runs as soon as possible. Start it now with `Start-ScheduledTask -TaskPath '\Syncora\' -TaskName 'Connector Sync'` and look at the log. If the log stays empty, see the hex codes above.

</details>

## Upgrade, uninstall and removing synced events

**Upgrade.** Download the new ZIP, check, unblock and extract it (Quick start, steps 2-4), and run its installer. No `-ServerUrl` or `-SourceId` is needed: `config.json` and the token are kept.

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-SyncoraConnector.ps1
```

The new version is copied beside the old one, `current` moves to it and the task is registered again. The previous version's folder is kept (older ones are removed), so **going back** is running the previous package's installer again. Re-installing the same version keeps its files unless you add `-Force`. Always run the installer from the extracted package, never from the installed folder.

**Uninstall.**

```powershell
# The task and the program files; keeps config.json, the token, the logs and status.json
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Syncora\Connector\current\Uninstall-SyncoraConnector.ps1"
# Everything, including config.json, the token, the logs and status.json (asks first; -Force does not)
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Syncora\Connector\current\Uninstall-SyncoraConnector.ps1" -Purge
```

`-WhatIf` shows what would go. With a custom `logging.directory`, `-Purge` deletes only the connector's `connector-*.jsonl` files there. After `-Purge`, also **revoke the token** in the web app (`/settings/tokens`).

**Removing the synced events.** Uninstalling never touches your events, in Google or on the Syncora server. To remove them, after uninstalling (so no run sends them again):

- in the web app: **Sources**, the source, **Remove synced events** (tick **Also delete this source** to delete it too); or
- with the CLI: `syncora sync remove <sourceId> --yes` (add `--delete-source` to delete the source too).

Either one deletes the calendar Syncora created in Google, with every event in it, and pauses the source. Calendars and events you created yourself are never touched.

## Security and privacy details

**What is read from Outlook**, per appointment, and nothing else: `Class`, `Start`, `End`, `StartUTC`, `EndUTC`, `AllDayEvent`, `StartTimeZone.ID`, `BusyStatus`, `Sensitivity`, `IsRecurring`, `GlobalAppointmentID` (or `EntryID` when it is empty), `Categories` (only when `filters.excludeCategories` is set), `Subject` (only when `privacy.subject` is `send` or `filters.excludeSubjectPatterns` is set) and `Location` (only when `privacy.location` is `send`). Recipients, the organizer, the body, attachments and attendee lists are **never** read. The connector only reads: it never changes, creates or deletes anything in Outlook, and never closes it.

**No Outlook security prompt.** None of these properties is protected by Outlook's Object Model Guard, so Outlook never shows "A program is trying to access e-mail address information", even without up-to-date antivirus status.

**Applied on the PC, before anything is sent:** filters first (excluded events are counted, never logged); then subject and location only if you opted in (a private event never, by default), cleaned by the same rules as the server's own; ids as the lowercase hex SHA-256 of `GlobalAppointmentID|<start in UTC>`: stable from run to run, one per occurrence, and revealing nothing. The server applies the source's policy again before storing (defence in depth).

**Network.** One server: `server.url`. TLS 1.2 or later; redirects are never followed (the token goes nowhere else); the Windows proxy (or `server.proxy`) with your Windows credentials. Two requests per run: `GET /api/connector/session?sourceId=...` and `POST /api/sources/<sourceId>/snapshots`, with `Authorization: Bearer <token>`, an `Idempotency-Key` (one per run, the same on retries, so a retried request is never applied twice) and `User-Agent: SyncoraConnector/<version> (PowerShell <version>)`. Retries: up to `server.retries` after a network error, 5xx or 429, waiting `Retry-After` (at most 300 s) or 2 s doubled per attempt (at most 60 s, with jitter). At most the server's `maxSnapshotEvents` (3000) events per request. The contract: [docs/connector-api.md](../../docs/connector-api.md).

**Files.**

| Path | What | Access |
|---|---|---|
| `%LOCALAPPDATA%\Syncora\Connector\<version>\` | The program (at most two versions) | Your profile's (you, SYSTEM, Administrators) |
| `%LOCALAPPDATA%\Syncora\Connector\current` | A junction to the installed version; the task runs from it | Your profile's |
| `%APPDATA%\Syncora\config.json` | The configuration (no secret) | Your profile's |
| `%LOCALAPPDATA%\Syncora\credential.xml` | The token, DPAPI-encrypted for your account | **You only** (inheritance removed) |
| `%LOCALAPPDATA%\Syncora\status.json` | The last 20 runs (counts and codes) | Your profile's |
| `%LOCALAPPDATA%\Syncora\logs\` | The logs (counts and codes) | Your profile's |
| Task Scheduler `\Syncora\Connector Sync` | Runs as you, only while you are logged on, not elevated | Yours |

**Signatures.** A release's scripts are Authenticode-signed when the project has a code-signing certificate configured; the release notes say whether they are. Check a script with `Get-AuthenticodeSignature .\Invoke-SyncoraSync.ps1`. Either way, the SHA-256 file lets you check the ZIP you downloaded.

## Command reference

All scripts take the common `-WhatIf` (show changes without making them) where they change something. Start each one as `powershell -ExecutionPolicy Bypass -File <script> <parameters>`.

**`Install-SyncoraConnector.ps1`** (from the extracted package)

| Parameter | Default | What it does |
|---|---|---|
| `-ServerUrl <url>` | asked for | Your server; used only to create `config.json`. |
| `-SourceId <guid>` | asked for | Your source; used only to create `config.json`. |
| `-IntervalMinutes <n>` | `60` | Minutes between runs, 15 to 1440. |
| `-Launcher Conhost\|Hidden` | `Conhost` | How the task starts PowerShell ([details](#running-without-a-window)). |
| `-SetToken` / `-SkipToken` | asks only when no token is saved | Always ask / never ask for the token. |
| `-SkipTest` | | Do not run test mode. |
| `-NoSchedule` | | Do not register the task. |
| `-Force` | | Copy the files again when this version is already installed. |
| `-NonInteractive` | | Never prompt (`-ServerUrl` and `-SourceId` are then required for a first install). |

Exit 0, 2 (invalid or missing input) or 1.

**`Invoke-SyncoraSync.ps1`** (one run, then exit)

| Parameter | What it does |
|---|---|
| (none) | A sync run: check the token, read Outlook, send. |
| `-Test` | [Test mode](#test-mode); with `-Format Table\|Json` and `-OutFile <path>`. |
| `-SetToken` / `-ResetToken` | Save a token / delete the saved token. |
| `-ConfigPath <file>` | Another configuration file. |
| `-NonInteractive` | Never prompt (scheduled runs). |
| `-LogLevel debug\|info\|warn\|error` | Overrides `logging.level`. |
| `-Quiet` | Nothing on the console but the test output. |
| `-WhatIf` | Read Outlook and build the snapshot, but do not send it. |

Only one of `-Test`, `-SetToken` and `-ResetToken`; `-Format` and `-OutFile` only with `-Test`. Exit codes: [above](#exit-codes).

**`Get-SyncoraStatus.ps1`**: `-Json` (one JSON object), `-History` (the last 20 runs). Exit 0.

**`Uninstall-SyncoraConnector.ps1`**: `-Purge` (also the configuration, token, logs and status), `-Force` (with `-Purge`: do not ask). Exit 0 or 1.

## FAQ

**Does Outlook need to be open?** No. If Classic Outlook is not running, Windows starts it in the background when the connector asks for it, as long as the profile opens without a prompt. The connector never closes Outlook (it may be the one you are using).

**Does it run while the screen is locked?** Yes: a locked screen still counts as logged on. It does not run while you are signed out; the next start after you sign in catches up (at log on + 2 minutes, and a missed start runs as soon as possible). This is part of what #19 measures.

**Does it run on a laptop on battery?** Yes: the task starts on battery and is not stopped when the laptop unplugs. A run usually takes seconds.

**How often does it run? Can I run it now?** Every hour by default (`-IntervalMinutes` when installing, 15 to 1440). Run it now with `Start-ScheduledTask -TaskPath '\Syncora\' -TaskName 'Connector Sync'`.

**Can I use it on several PCs?** Give each PC (each Outlook calendar you sync) **its own source** in the web app and install the connector there with that source's id. Two PCs sending to the same source would each send a complete snapshot of their own view, and a complete snapshot removes events it does not contain. If the same mailbox is in Outlook on two PCs, install the connector on one of them.

**Several Windows users on one PC?** Install it for one of them. The token, configuration and logs are per user, but the scheduled task's name (`\Syncora\Connector Sync`) is the same for the whole PC, so a second user's installer would collide with the first one's task.

**Does it work with New Outlook?** No. New Outlook has no interface a program can read; the connector stops with exit 4 (`NEW_OUTLOOK`). Switch back to Classic Outlook.

**What about Microsoft 365 or Exchange Online calendars?** The connector reads what Classic Outlook has in your profile: your Microsoft 365 or Exchange mailbox's calendar (`"default"`), another mailbox or data file in the profile (by its display name) and any calendar folder by its path. A calendar that is only on the web (Outlook on the web, not in your Classic Outlook profile) is not read. Test mode's summary shows which calendars were found.

**Does it need administrator rights or change system settings?** No. It installs under your profile, the task runs as you without elevation, and the execution policy is not changed.

**Can my Syncora administrator see my meeting subjects?** Only if you send them (`privacy.subject: "send"`) and the source's policy keeps them. By default the server stores availability, times and flags only.

## For developers

The connector is plain PowerShell (Windows PowerShell 5.1 and PowerShell 7), tested with Pester 5.7.1 and checked with PSScriptAnalyzer. Layout, code rules, the test seams and how each part plugs in: [CONTRIBUTING.md](CONTRIBUTING.md).

```powershell
cd connectors\windows
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-Tests.ps1   # Windows PowerShell 5.1
pwsh -NoProfile -File ./tests/Invoke-Tests.ps1                                      # PowerShell 7 (also Linux and macOS)
pwsh -NoProfile -File ./tests/Invoke-Analyzer.ps1                                   # PSScriptAnalyzer
pwsh -NoProfile -File ./build/New-ConnectorPackage.ps1                              # the release ZIP, in dist/
```

- **Outlook without Outlook:** `tests/FakeOutlook.ps1` is a fake COM object model whose appointments fail the test if the connector reads a property it must never touch.
- **Golden files:** test mode's table and JSON are compared with `tests/fixtures/test-mode-table.txt` and `test-mode-snapshot.json`. After a deliberate change, set `$env:SYNCORA_UPDATE_FIXTURES = '1'`, run the tests and review the diff.
- **Release:** set `VERSION` in a pull request, merge, then push a tag `connector-v<VERSION>`. `.github/workflows/connector-release.yml` runs the tests, builds `syncora-connector-windows-<version>.zip` and its `.sha256` with `build/New-ConnectorPackage.ps1` (signing the scripts when the `CONNECTOR_SIGNING_CERT` and `CONNECTOR_SIGNING_PASSWORD` secrets exist) and publishes the GitHub release. CI builds the package on every pull request.
