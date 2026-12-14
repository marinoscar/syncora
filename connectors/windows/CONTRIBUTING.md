# Developing the Syncora Windows connector

For people changing the connector. Using it: [README.md](README.md). The repository's own rules (issues, branches, the version bump, privacy) are in [AGENTS.md](../../AGENTS.md); the server contract is [docs/connector-api.md](../../docs/connector-api.md); the window decision is [docs/decisions/connector-windowless-run.md](../../docs/decisions/connector-windowless-run.md).

## Layout

| Path | What |
|---|---|
| `Invoke-SyncoraSync.ps1` | The entry point: one run, then exit. |
| `Install-SyncoraConnector.ps1` | Installs for the current user and registers the scheduled task. |
| `Get-SyncoraStatus.ps1` | The last run, the task, the token's expiry and the last problems in the log; `-Json`, `-History`. |
| `Uninstall-SyncoraConnector.ps1` | Removes the task and the program files; `-Purge` also the configuration, token, logs and status. |
| `lib/Config.ps1` | Defaults, the JSON file, environment and parameter overrides, the strict validator. |
| `lib/Log.ps1` | Content-free JSON-lines logging, rotation, retention, `status.json`. |
| `lib/ExitCodes.ps1` | The exit-code table, typed errors, `nextStep`. |
| `lib/Outlook.ps1` | Classic Outlook through COM: detection, calendars, reading, mapping, ids. |
| `lib/Privacy.ps1` | The privacy policy and filters (pure functions; ports of the server's `sanitizeLocation` and `sanitizeSubject`). |
| `lib/Snapshot.ps1` | The scan window; building, validating, capping (`maxSnapshotEvents`) and serialising the snapshot. |
| `lib/TestMode.ps1` | `-Test` output (the table and the JSON, `-OutFile`) and `Assert-SyncoraNetworkAllowed`. |
| `lib/Api.ps1` | The HTTP layer (`Invoke-SyncoraHttp`), the session call and the snapshot request with its retries; the only file that makes a request. |
| `lib/Token.ps1` | The personal access token: DPAPI storage, the start-up check, the prompt, `-SetToken`, `-ResetToken`. |
| `lib/TimeZones.ps1` | Windows time zone ids to IANA names (CLDR). |
| `lib/Install.ps1` | Install, upgrade and uninstall: the version folders, the `current` junction, `config.json`, the task definition and small wrappers around every Windows-only call. |
| `lib/StatusReport.ps1` | `Get-SyncoraStatus.ps1`'s report: exit-code and Task Scheduler result meanings, the next step in words, the log's last problems. |
| `config.example.json`, `config.schema.json` | The defaults; JSON Schema (draft 2020-12) for editors, kept equal to the validator by a test. |
| `VERSION` | The connector version, read at start and by the packager. |
| `build/New-ConnectorPackage.ps1` | Builds the release ZIP and its `.sha256` (development only; not in the ZIP). |
| `tests/` | Pester 5 tests and the CI runners (development only). |
| `tools/spike/` | The windowless-run probe kit of #19 (development only). |

The installer copies everything except `tests/`, `tools/`, `build/`, `dist/`, `TestResults/` and top-level dot files. The release ZIP is stricter: an allowlist of the top-level `*.ps1`, `lib/`, `README.md`, `VERSION`, `config.example.json`, `config.schema.json` and a `LICENSE` if one is added.

## Tests and checks

Requirements: Pester 5.7.1 and PSScriptAnalyzer, for each shell you test with (Windows PowerShell 5.1 and PowerShell 7 keep separate module folders).

```powershell
Install-Module Pester -RequiredVersion 5.7.1 -Scope CurrentUser -Force -SkipPublisherCheck
Install-Module PSScriptAnalyzer -Scope CurrentUser -Force

powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-Tests.ps1   # Windows PowerShell 5.1
pwsh -NoProfile -File ./tests/Invoke-Tests.ps1                                      # PowerShell 7
pwsh -NoProfile -File ./tests/Invoke-Analyzer.ps1                                   # PSScriptAnalyzer
pwsh -NoProfile -File ./build/New-ConnectorPackage.ps1                              # dist/syncora-connector-windows-<version>.zip
```

- `Invoke-Tests.ps1` writes NUnit XML to `TestResults/` and exits 1 when a test fails. `Invoke-Analyzer.ps1` uses the default rules (`PSScriptAnalyzerSettings.psd1`; the tests use `tests/PSScriptAnalyzerSettings.psd1`) and exits 1 on any Error.
- CI runs both on `windows-latest`, under 5.1 and 7, and builds the package (job "Windows connector (PowerShell 5.1 and 7)" in `.github/workflows/ci.yml`). Most tests also run on PowerShell 7 for Linux or macOS; Windows-only parts skip there with `-Skip:(-not $IsWindowsLike)` (`tests/TestHelpers.ps1`).
- **The fake Outlook** (`tests/FakeOutlook.ps1`) is a COM object model whose appointments record any read of a property the connector must never touch.
- **The contract:** produced snapshots are checked against `packages/contract/schema/snapshot.schema.json` with `Test-Json` on PowerShell 7.4+ and with ajv when the repository's `node_modules` is installed (otherwise those tests skip). `tests/fixtures/policy-cases.json` holds inputs and the server's own `sanitizeLocation`/`sanitizeSubject` results; the PowerShell ports must give the same.
- **Sending** is tested with a fake HTTP layer (`tests/Send.Tests.ps1` mocks `Invoke-SyncoraHttp`, and `Wait-SyncoraRetry` so no test sleeps) and over real HTTP against the loopback test server (`Start-SyncoraTestHttpServer` in `tests/TestHelpers.ps1`, also used by `tests/Token.Tests.ps1`).
- **Golden files:** test mode's table and JSON are compared with `tests/fixtures/test-mode-table.txt` and `test-mode-snapshot.json`, built from the fake Outlook with a fixed clock and time zone. After a deliberate change, set `$env:SYNCORA_UPDATE_FIXTURES = '1'`, run the tests and review the diff.
- **Install** (`tests/Install.Tests.ps1`) mocks every Windows-only wrapper; on Windows it also registers a real task under a unique `\SyncoraTest-<guid>\` folder and reads it back, and creates and switches a real junction.
- **The package** (`tests/Package.Tests.ps1`) builds the ZIP and checks it holds exactly the expected entries, with forward slashes, no test, tool or build file, and that the installer would copy every file of the extracted ZIP.

## Rules for the source

- It runs on Windows PowerShell 5.1: no `??`, `?.`, ternary, `&&`/`||`, `ForEach-Object -Parallel`, `ConvertFrom-Json -AsHashtable` (use `ConvertTo-SyncoraHashtable`) or `Test-Json`. `tests/Source.Tests.ps1` checks this, and the 5.1 CI run parses every file.
- Source files and documents in this folder (`*.ps1`, `*.psd1`, `*.json`, `*.md`, `VERSION`) are ASCII (`tests/Source.Tests.ps1`). Files the connector writes are UTF-8 without a byte order mark (`[IO.File]::WriteAllText` with `New-Object Text.UTF8Encoding $false`; 5.1's `Set-Content -Encoding UTF8` writes one).
- Code runs under `Set-StrictMode -Version 2.0` and `$ErrorActionPreference = 'Stop'`.
- Nothing from Outlook, the token or a server response goes into a log, `status.json` or an error message: log through `Write-SyncoraLog` with whitelisted fields, and give `New-SyncoraError` a message that names fields and codes only.

## How the parts fit

- **The pipeline:** `Invoke-SyncoraPipeline -Context` in `Invoke-SyncoraSync.ps1`. The context holds `Mode` (`sync`, `test`, `set_token`, `reset_token`), `Config` (the validated ordered hashtable), `RunId`, `ConnectorVersion`, `Interactive`, `NonInteractive`, `Format`, `OutFile` and `Cmdlet` (call `$Context.Cmdlet.ShouldProcess(...)` before a change when it is not `$null`). It returns `@{ ExitCode = ...; Code = '...'; Status = @{ ...whitelisted fields... } }` or throws `New-SyncoraError`. The entry point logs `run.end` and writes `status.json` with the `Status` fields.
- **The snapshot:** in sync and test modes the pipeline leaves the validated snapshot on `$Context.Snapshot` (`ConvertTo-SyncoraSnapshotJson -Snapshot ... [-Pretty]` serialises it) and the reader's counts on `$Context.Read`. Test mode prints it (`Write-SyncoraTestOutput`) and returns; sync mode goes on to `Invoke-SyncoraSnapshotSend`, which caps it (`Limit-SyncoraSnapshotEvent`), sends it (`Send-SyncoraSnapshot`) and leaves the HTTP outcome on `$Context.SendResult` and the key on `$Context.IdempotencyKey`.
- **Reading Outlook:** `Items.Sort('[Start]')`, `IncludeRecurrences = $true` (each occurrence, never the series master), `Restrict` on the window in the user's short date and time format, one day wider on each side, then `GetFirst`/`GetNext`; the exact window is enforced again on `StartUTC`/`EndUTC`. Timed events go out as UTC, all-day events as the local dates Outlook stores (end exclusive); `BusyStatus` 0-4 maps to `free`, `tentative`, `busy`, `out_of_office`, `working_elsewhere`, anything else `unknown`. Ids are the SHA-256 of `GlobalAppointmentID|<start UTC>` (`EntryID` when the former is empty); raw ids never leave `lib/Outlook.ps1`. COM objects are released as soon as they are used, and Outlook is never quit.
- **Token:** in sync mode `Resolve-SyncoraToken` runs before Outlook is read and leaves `$Context.Token` (a `SecureString`), `$Context.Session` (the session call's `data`), `$Context.TokenExpiry` and `$Context.TokenStatus`. Turn the token into text only for the `Authorization` header, at the request: `'Bearer ' + (Get-SyncoraPlainToken -Token $Context.Token)`.
- **Network:** every request goes through `Invoke-SyncoraHttp -Method -Uri -Headers -Body -TimeoutSeconds -Proxy -Context` in `lib/Api.ps1`. It calls `Assert-SyncoraNetworkAllowed` first (it throws `NETWORK_IN_TEST_MODE` in test mode), never throws for an HTTP status or a network failure, and returns `@{ Status; Headers; Body; NetworkError }` (`NETWORK_TIMEOUT`, `NETWORK_DNS`, `NETWORK_CONNECT`, `NETWORK_TLS`, `NETWORK_PROXY`, `NETWORK_CLOSED`, `NETWORK_ERROR`, or `$null`). `lib/Api.ps1` is the one file allowed to name a web cmdlet or an HTTP type (`tests/TestMode.Tests.ps1` checks it).
- **Errors:** `throw (New-SyncoraError -Code 'SERVER_UNREACHABLE' -Exit $SyncoraExit.ServerUnreachable -Message '...')`. Any other exception ends the run with exit 1 and is logged by type and HResult only.
- **Logging:** `Write-SyncoraLog -Event 'snapshot.sent' -Level info -Data @{ received = 10; httpStatus = 201 }`. A new field is added to `$script:SyncoraFieldKinds` in `lib/Log.ps1` with a test.
- **Status:** return whitelisted fields in the pipeline's `Status`. The entry point adds `nextStep` (`Get-SyncoraNextStep`) to a run that did not succeed. `Read-SyncoraStatus` reads the file back, and `Get-SyncoraExitMeaning` turns an exit code into its meaning.
- **Install and schedule:** the task is plain data from `Get-SyncoraTaskDefinition` (`lib/Install.ps1`); `Register-SyncoraScheduledTask` turns it into the ScheduledTasks cmdlets' objects. A new launcher is one branch there and one test. Every Windows-only call (Task Scheduler, the junction, `Unblock-File`, the connector process, `Read-Host`) is a small wrapper the tests mock.
- **New files** go in `lib/` and are dot-sourced by the entry point next to the others; the package picks them up.

## Releasing

1. In a pull request, set `VERSION` (Semantic Versioning) and describe the change in the root `CHANGELOG.md`.
2. After the merge, publish it, either way:
   - **From GitHub (no git needed):** Actions > **Connector release** > **Run workflow**, branch `main`, tick **publish**. The workflow creates the tag `connector-v<VERSION>` at the commit it tested and built. It refuses to publish from another branch or over an existing release.
   - **With git:** tag the merge commit and push the tag:
     ```bash
     git tag connector-v0.1.0 && git push origin connector-v0.1.0
     ```
3. `.github/workflows/connector-release.yml` checks the version (a pushed tag must equal `VERSION`), runs the Pester suite, builds `syncora-connector-windows-<version>.zip` and `<zip>.sha256` with `build/New-ConnectorPackage.ps1` and creates the GitHub release with both files (a version with a `-` suffix is a pre-release). Run it by hand with **publish** unticked for a dry run: the files become a workflow artifact and no tag or release is made.
4. Check the release page: the ZIP and its `.sha256` are attached, and the web app's Windows tab ("Download") now reaches it.
5. **Signing (optional):** add the repository secrets `CONNECTOR_SIGNING_CERT` (a code-signing certificate with its private key, as a base64 PFX: `[Convert]::ToBase64String([IO.File]::ReadAllBytes('cert.pfx'))`) and `CONNECTOR_SIGNING_PASSWORD`. Every `.ps1` in the ZIP is then Authenticode-signed with a SHA-256 signature and timestamped (`http://timestamp.digicert.com`); without them the scripts ship unsigned and the release notes say so.
