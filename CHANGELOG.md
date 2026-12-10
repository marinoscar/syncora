# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.3.1] - 2026-12-10

### Fixed

- **A refused snapshot says why** (#42). `POST /api/sources/:id/snapshots` answers `400` with `code: "INVALID_SNAPSHOT"` and the content-free `details.issues` (`path: message` lines, never a value), and `400 INVALID_IDEMPOTENCY_KEY` for a bad `Idempotency-Key`; before, the platform reduced both to `BAD_REQUEST`. The app's error codes are now registered with the platform. `GOOGLE_NOT_CONFIGURED` is now always `503` (the connect route answered `400`). `syncora snapshot push` shows the code and the issues. `docs/connector-api.md` shows the real body.

## [0.3.0] - 2026-12-10

### Added

- **Web app: a Windows tab in Connector setup** (#27). A source's **Connector setup** card now has two tabs. **Windows** (the default) links to the latest connector release, notes the SHA-256 check, shows the install command with this server's address and the source id filled in, with a copy button, and links to the connector guide. **CLI and API** holds the `syncora snapshot push` and `curl` examples that were there before.
- **Windows connector release** (#27). A tag `connector-v<version>` runs `.github/workflows/connector-release.yml`: it checks the tag against `connectors/windows/VERSION`, runs the Pester suite, builds `syncora-connector-windows-<version>.zip` (the scripts, `lib/`, the README and the configuration files; no tests or tools) and its `.sha256` file with `connectors/windows/build/New-ConnectorPackage.ps1`, and attaches both to a GitHub release. The scripts are Authenticode-signed when the `CONNECTOR_SIGNING_CERT` and `CONNECTOR_SIGNING_PASSWORD` secrets exist. A manual run is a dry run (a workflow artifact, no release); CI builds the package on every pull request.
- **Docs:** the connector's user guide, rewritten (`connectors/windows/README.md`: quick start, test mode, every setting and privacy recipes, the token, running without a window by five methods, logs and status, exit codes, troubleshooting, upgrade and uninstall, security details, FAQ); `connectors/windows/CONTRIBUTING.md` for developers; `docs/connector-windows.md`, linked from the README and the deploy runbook ("Connect a Windows PC").

### Windows connector

- **Connector 0.1.0** (epic #18), the first release of the Windows PowerShell connector: the windowless-run decision and probe kit (#19); the session call and the published snapshot schema it uses (#20); configuration, content-free logs, `status.json` and the single-instance lock (#21); the Classic Outlook reader with the privacy policy applied on the PC (#22); test mode (#23); the DPAPI-stored personal access token (#24); sending with retries and idempotency (#25); install, the windowless scheduled task, status and uninstall (#26).

## [0.2.0] - 2026-12-10

### Added

- **Connector session call** (#20). `GET /api/connector/session?sourceId=<uuid>` (`calendar:write`; a session or a personal access token) tells a connector who it is, how long its token lives (`credential.expiresAt`, the token's own expiry; never the token), the window to scan now, the source's field policy and the server's limits and snapshot version. A source of another user answers 404.
- **Published snapshot JSON Schema** (#20). `packages/contract/schema/snapshot.schema.json`, generated from the contract with `npm run schema --workspace=@syncora/contract`, with a test that fails when it is stale, and served without authentication at `GET /api/connector/snapshot.schema.json` for connectors that cannot import zod.
- **Docs:** `docs/connector-api.md` (the session call, the schema, the snapshot request and the mapping of responses to the connector's exit codes).

## [0.1.2] - 2026-12-09

### Fixed

- **The VPS deploy builds** (#34). `syncora deploy install` failed at the build step with `lstat …/apps/stack-agent: no such file or directory`: the platform's `vps.compose.yml` builds the stack-agent sidecar from a folder only the platform repository has. A new app overlay, `infra/compose/app.vps.stack-agent-image.compose.yml`, runs the platform's published image (`ghcr.io/marinoscar/enterpriseappbase-stack-agent`, pinned to the platform version) instead. A CLI test keeps the pin equal to the installed platform version.

## [0.1.1] - 2026-12-09

### Fixed

- **`syncora deploy install` on a server shared with other apps** (#30, #32; platform `0.1.0-next.46`, marinoscar/EnterpriseAppBase#1244).
  - **A changed port answer is used.** A host port another app holds (e.g. `GREPTIME_BIND_PG_PORT`) can be changed in the terminal UI or with `--answer GREPTIME_BIND_PG_PORT=<port>`. Before, the install judged the old value in `.env` and failed every run.
  - **`--resume` keeps changed answers.** It re-runs the environment step when an answer differs from `.env`.
  - **The failure names a free port.**

### Added

- **Docs:**
  - CLI README with install, login and the command reference (`apps/cli/README.md`).
  - The deploy runbook explains host ports on a shared server.

## [0.1.0] - 2026-12-07

### Added

- **First version** (epic #1), started from the platform starter:
  - **Calendar data model:** sources with a field policy, snapshot ingest with reconciliation and deletion safety, and Google Calendar push.
  - **Web app:** dashboard, sources, the Google connection and Syncora admin settings.
  - **`syncora` CLI:** sources, snapshot, runs, google, sync, events, status and mcp.
  - **MCP server** at `/api/mcp`, off by default.
  - **Deploy and in-app software update** runbook for `syncora.marin.cr`.
