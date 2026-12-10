# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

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
