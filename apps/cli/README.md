# syncora CLI

The `syncora` command-line client for a Syncora server.

- **Manage your calendar sync from a terminal.** Sources and their privacy policy, snapshots, the Google connection, pushes, events and health.
- **Submit snapshots** the way a connector does.
- **Bridge AI assistants** to Syncora's MCP server.
- **Deploy and update** the server itself.

**How it works:**
- **Interactive or scripted.** A terminal UI for people, and subcommands with `--json` output for scripts and CI.
- **The same rules as the web app.** It calls Syncora's REST API as you, with your permissions. Every field policy applies, so the CLI never shows a subject or location your policy hides.
- **Server:** `https://syncora.marin.cr` (or your own deployment).

---

## Install

**Requirements:**
- Node.js 24 or later, with npm;
- git;
- Linux, macOS, or Windows through WSL.

```bash
curl -fsSL https://raw.githubusercontent.com/marinoscar/syncora/main/install.sh | bash
```

**What the installer does:**
1. Clones the repository (shallow) into `~/.syncora/app`.
2. Builds the snapshot contract (`@syncora/contract`) and the CLI. It builds nothing else.
3. Puts a `syncora` shim in `~/.local/bin`.

**What it prints:** the version you have and the one it installs, each with its commit:

```
  current version: syncora 0.1.0 (72bc613)
  new version:     syncora 0.1.1 (a1b2c3d)
```

A first install prints `installing: …` instead. If `~/.local/bin` is not on your `PATH`, the installer prints the line to add.

Check it:

```bash
syncora --version     # 0.1.1 (platform 0.1.0-next.46)
syncora --help
```

### Install a specific branch or tag

Set the variable on `bash`, not on `curl`: a variable placed before a command in a pipeline only reaches that one command.

```bash
# Works: INSTALL_REF reaches the installer
curl -fsSL https://raw.githubusercontent.com/marinoscar/syncora/main/install.sh | INSTALL_REF=v0.2.0 bash

# Does NOT work: this sets INSTALL_REF for curl only
INSTALL_REF=v0.2.0 curl -fsSL https://raw.githubusercontent.com/marinoscar/syncora/main/install.sh | bash
```

### Install from a local clone

Already have the repository, or working offline? Point the installer at the clone. It installs the clone's current branch (committed work only).

```bash
INSTALL_SRC=/path/to/syncora bash /path/to/syncora/install.sh
```

### Installer environment variables

| Variable | Default | What it does |
|---|---|---|
| `INSTALL_REF` | `main` (with `INSTALL_SRC`: the clone's current branch) | Branch or tag to install |
| `INSTALL_SRC` | — | Install from a local clone instead of GitHub |
| `INSTALL_REPO` | `https://github.com/marinoscar/syncora.git` | Git URL to clone, e.g. a fork |
| `INSTALL_BIN_DIR` | `~/.local/bin` | Where the `syncora` shim goes |
| `INSTALL_UNINSTALL` | — | `1` removes the CLI |

### Update

Run the install command again. The installer finds `~/.syncora/app`, fetches the new revision, rebuilds, and prints the old and new version.

### Uninstall

```bash
curl -fsSL https://raw.githubusercontent.com/marinoscar/syncora/main/install.sh | INSTALL_UNINSTALL=1 bash
```

This removes `~/.syncora/app` and the shim. Your login in `~/.syncora/config.json` is kept; delete `~/.syncora` to remove that as well.

### Run from a checkout (developers)

```bash
npm install
npm run build --workspace=@syncora/contract
npm run build --workspace=cli
node apps/cli/dist/cli.js --help      # or: npm run dev --workspace=cli -- --help
```

## Log in

```bash
syncora login --server https://syncora.marin.cr
```

**How the login works:**
1. The device flow prints a code and opens your browser.
2. You sign in and approve the machine there.
3. The CLI stores a token in `~/.syncora/config.json` (mode `0600`).

`syncora config` shows the server and a masked token hint; it never prints the token.

| Situation | How |
|---|---|
| A machine without a browser | `syncora login --server https://syncora.marin.cr --no-browser`, then open the printed URL anywhere |
| You already have a personal access token | `syncora login --server https://syncora.marin.cr --token pat_...` |
| CI, containers, a connector machine | Skip `login`. Set `SYNCORA_SERVER_URL` and `SYNCORA_TOKEN` |
| Name the machine in the token list | `--device-name "work laptop"` |

Personal access tokens are created in the web app: **Settings → Personal access tokens**. Give each machine or connector its own token, so you can revoke one without touching the others.

## The terminal UI

Run `syncora` with no arguments in a real terminal. It opens the terminal UI.

- **Keys:** ↑ ↓ move, Enter selects, Esc goes up one level, and `q` quits from the top menu.
- **The menu changes with your login state.** Logged out, the entries that need a server are hidden.
- **Plain text:** set `NO_COLOR=1` or pass `--no-color`.
- **No UI:** set `SYNCORA_NO_TUI=1` to keep a bare `syncora` from opening it (useful in scripts).

## Commands

Every command has `--help` with its options, e.g. `syncora sources create --help`. Every command that reads or changes something accepts `--json` and then prints only JSON on stdout.

### Status at a glance

```bash
syncora status            # Google connection, every source, last snapshot, last push, stale flag
syncora status --json
```

### Sources and their privacy policy

A **source** is one calendar feed into Syncora: today an Outlook Desktop calendar, through a connector. Each source carries:
- a **field policy**: what may leave your machine and reach Google;
- a **scan window**: how far back and ahead the connector reads;
- a **push schedule**.

A new source starts private:
- the title is replaced by a generic one ("Busy");
- there is no location;
- private events show availability only.

```bash
syncora sources list
syncora sources create "Work Outlook"                               # private defaults
syncora sources create "Work Outlook" --subject actual --location omit --past-days 7 --future-days 60
syncora sources show <id>                                           # policy, window and health

# Change the policy or schedule (only what you pass changes)
syncora sources policy <id> --subject generic --title "Busy (work)"
syncora sources policy <id> --subject actual --location actual
syncora sources policy <id> --push-interval 60 --stale-after 24      # minutes between pushes; hours before "stale"

syncora sources pause <id>     # stop pushing to Google (snapshots are still accepted)
syncora sources resume <id>
syncora sources delete <id>    # deletes the source and the events Syncora holds for it
```

| Option | Values | Meaning |
|---|---|---|
| `--subject` | `generic` \| `actual` | Send the real title, or replace it with `--title` |
| `--title` | text | The generic title (default `Busy`) |
| `--location` | `omit` \| `actual` | Send the location or not |
| `--private` | `availability_only` | How events marked private in Outlook are sent |
| `--past-days`, `--future-days` | days | The window the connector scans (default 7 back, 60 ahead) |
| `--push-interval` | minutes | Time between scheduled pushes to Google |
| `--stale-after` | hours | A source with no snapshot for this long is flagged stale |

The server applies the policy again when a snapshot arrives. A connector that sends more than the policy allows has the extra fields dropped before they are stored.

### Snapshots: what a connector sends

A **snapshot** is the full list of events in the scan window, read from the source at one moment.

**How a snapshot is reconciled:**
- Syncora compares it with what it already holds: new events are added, changed ones updated, and missing ones deleted.
- **Deletes are safe:** only a snapshot marked `"complete": true` can delete, and only events inside its window. An incomplete snapshot never deletes anything.
- **The format is strict:** attendees, organizer, body and attachments are refused, not ignored.

**Commands:**
- `validate` checks a file offline against the same contract the server uses.
- `push` validates first, then submits.

```bash
syncora snapshot validate snapshot.json                 # offline, no login needed
syncora snapshot push snapshot.json --source <id>
cat snapshot.json | syncora snapshot push - --source <id>
syncora snapshot push snapshot.json --source <id> --idempotency-key 2026-12-09-run-1   # a retry that cannot double-apply
```

A sample file that validates is in [`examples/snapshot.sample.json`](examples/snapshot.sample.json):

```json
{
  "version": 1,
  "window": { "start": "2026-12-01T00:00:00Z", "end": "2027-02-01T00:00:00Z" },
  "complete": true,
  "client": { "name": "manual", "version": "1.0.0" },
  "events": [
    { "id": "sample-standup-20261210", "start": "2026-12-10T09:00:00-06:00", "end": "2026-12-10T09:15:00-06:00",
      "timeZone": "America/Chicago", "subject": "Team stand-up", "availability": "busy", "recurring": true },
    { "id": "sample-offsite", "start": "2026-12-15", "end": "2026-12-17", "allDay": true,
      "subject": "Planning offsite", "location": "Room A", "availability": "out_of_office" }
  ]
}
```

| Field | Rule |
|---|---|
| `version` | `1` |
| `window.start`, `window.end` | ISO date-times with an offset; at most 400 days |
| `complete` | `true` only when every event in the window was read without error |
| `events[].id` | A stable opaque id, unique in the snapshot; each instance of a recurring meeting has its own |
| `events[].start`, `end` | ISO date-time with an offset, or `YYYY-MM-DD` with `"allDay": true` (the end is exclusive: the day after the last day) |
| `events[].availability` | `free`, `busy`, `tentative`, `out_of_office`, `working_elsewhere` or `unknown` (default `busy`) |
| `events[].subject`, `location` | Optional; sent only when your policy allows them |
| `events[].private`, `recurring`, `timeZone` | Optional |
| events | At most 3,000 per snapshot |

### Runs: snapshot and push history

```bash
syncora runs <source-id>               # snapshots and pushes, newest first, with counts and error codes
syncora runs <source-id> --snapshots   # only snapshots (received, added, updated, deleted, unchanged)
syncora runs <source-id> --pushes      # only pushes to Google
```

### Google Calendar

Syncora writes into a calendar it creates in your Google account. It only touches events it created, and never reads, changes or deletes your own events.

```bash
syncora google status        # connected or not
syncora google connect       # prints the Google consent link; open it in a browser
syncora google disconnect    # revokes Syncora's access (the calendars it created stay in Google)
```

### Sync to Google

Pushes run on each source's schedule and after each snapshot. To run one now:

```bash
syncora sync now <source-id>                       # queue a push now
syncora sync remove <source-id> --yes                   # delete the Google calendar Syncora created for it, and pause the source
syncora sync remove <source-id> --delete-source --yes   # also delete the source
```

`sync remove` refuses to run without `--yes`, so it cannot delete by accident. Your own Google events are never touched.

### Events

The synchronized events as Syncora stores them, after the field policy:

```bash
syncora events                                   # yesterday to a week ahead (the default range is -1 to +7 days)
syncora events --from -7 --to +30                # day offsets from today
syncora events --from 2026-12-01T00:00:00Z --to 2026-12-31T23:59:59Z
syncora events --source <id> -q "stand-up" --limit 50
syncora events --json | jq '.[].start'
```

### MCP: Syncora for AI assistants

Syncora is an MCP server at `/api/mcp`, off by default. Hosted assistants (Claude, ChatGPT) connect to it directly over OAuth (see [docs/mcp.md](../../docs/mcp.md)). A client that only speaks stdio uses the CLI as a bridge:

```bash
syncora mcp serve          # stdio ⇄ POST /api/mcp, as the logged-in user
syncora mcp status         # on or off, and the address (administrator)
syncora mcp enable         # administrator
syncora mcp disable        # every call answers 503
```

A stdio client configuration, for example in a desktop assistant's MCP settings:

```json
{
  "mcpServers": {
    "syncora": { "command": "syncora", "args": ["mcp", "serve"] }
  }
}
```

The bridge uses the CLI's stored login, or `SYNCORA_SERVER_URL` and `SYNCORA_TOKEN`. The tools are read-only, except `sync_run_now`; the list is in [docs/mcp.md](../../docs/mcp.md).

### Any API call

`syncora api` calls any REST endpoint as you. The body goes to stdout and everything else to stderr, so `--raw | jq` stays clean.

```bash
syncora api GET /api/auth/me
syncora api GET /api/sources --raw | jq '.data[].name'
syncora api POST /api/sources/<id>/snapshots --data @snapshot.json
```

### Deploy and update the server

These commands run **on the server** (a Linux VPS with Docker). The full procedure for `syncora.marin.cr` is in [docs/runbooks/deploy.md](../../docs/runbooks/deploy.md).

```bash
syncora deploy doctor                                   # check the prerequisites
syncora deploy install --domain syncora.marin.cr        # first install: TLS certificate, database, migrations, seed
syncora deploy update                                   # bring the server to the latest revision
syncora deploy status                                   # is the deployment healthy
syncora deploy about                                    # what the server says it runs
syncora deploy certs                                    # inspect or renew the TLS certificate
syncora deploy runner install                           # the host runner that applies updates started from the web app
```

**Two ways to update the server:**
- Run `syncora deploy update` on the server.
- Or install the runner once, and start updates in the web app at **Administration → Software update**.

`deploy install --non-interactive --answers-file prod.env` installs without prompts.

### Worker node

`syncora node` runs a machine as a worker for the server's background job queue (`enroll`, `start`, `status`, `logs`, `doctor`). Syncora's calendar jobs are server-only, because Google tokens never leave the server, so most deployments do not need a worker node.

## Scripting

**Output:**
- `--json` prints JSON on stdout and nothing else there. Messages and errors go to stderr.
- Ids can be long: take them from `--json` output (`syncora sources list --json | jq -r '.[0].id'`).

**Exit codes** (the same for every command):

| Code | Meaning |
|---|---|
| 0 | Success |
| 1 | Failure (including an invalid snapshot: nothing was sent) |
| 2 | Usage: unknown command, missing argument |
| 3 | The server answered with an error (4xx/5xx other than 401) |
| 4 | The server could not be reached (DNS, refused, TLS, timeout) |
| 5 | Not logged in, or the token expired or was revoked: run `syncora login` again |
| 6 | A prerequisite is not met, so nothing was attempted (e.g. `deploy doctor`) |

Example, a cron job submitting a snapshot file produced elsewhere:

```bash
#!/usr/bin/env bash
set -euo pipefail
export SYNCORA_SERVER_URL=https://syncora.marin.cr
export SYNCORA_TOKEN="$(cat ~/.config/syncora-token)"   # a PAT, readable only by you
syncora snapshot push /data/outlook-snapshot.json --source "$SOURCE_ID" --json > /var/log/syncora-last.json
```

## Files and environment

| Path or variable | What it is |
|---|---|
| `~/.syncora/config.json` | The server URL and token from `syncora login` (mode `0600`) |
| `~/.syncora/app` | The installed CLI (managed by the installer) |
| `SYNCORA_SERVER_URL` | Server to use; overrides the stored one |
| `SYNCORA_TOKEN` | Personal access token to use; overrides the stored one |
| `SYNCORA_NO_TUI` | `1`: a bare `syncora` prints help instead of opening the terminal UI |
| `NO_COLOR` | Plain text output |

The environment wins over the stored login.

## Privacy

The CLI follows the same rules as the server:
- **No token output.** It never prints a token. `config` shows a masked hint only.
- **Policy applies.** It shows event subjects and locations only where your field policy keeps them. `events` and `runs` read what the server stored, after the policy.
- **Local validation.** `snapshot validate` runs locally and sends nothing.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `Not logged in` (exit 5) | `syncora login --server https://syncora.marin.cr`, or set `SYNCORA_SERVER_URL` and `SYNCORA_TOKEN` |
| Exit 5 with a token that used to work | It expired or was revoked. Create a new one in **Settings → Personal access tokens** |
| `The snapshot is invalid (nothing was sent)` | The message lists each problem with its path (e.g. `events.3.end`). Fix the file and run `snapshot validate` again |
| `unrecognized key: attendees` | The contract refuses fields Syncora never stores. Remove them at the connector |
| Events do not reach Google | `syncora google status` (connected?), `syncora sources show <id>` (paused? stale?), then `syncora runs <id> --pushes` for the error code |
| Old events were not removed | Only a `"complete": true` snapshot deletes, and only inside its window |
| `syncora: command not found` | Add `~/.local/bin` to `PATH` (the installer prints the line) |
| MCP calls answer 503 | MCP is off: `syncora mcp enable` (administrator) or **Administration → Syncora → MCP server** |
