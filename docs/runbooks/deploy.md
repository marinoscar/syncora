# Runbook: deploy Syncora to a server, and update it

This runbook covers four jobs:

- Install Syncora on one Linux server at `https://syncora.marin.cr`.
- Update it later, from the admin UI or the CLI.
- Point a connector at it.
- Connect AI assistants.

Commands run on the server, as a user who can run Docker, unless a step says otherwise.

## 1. Before you start

| Need | Detail |
|---|---|
| Server | Linux with Docker Engine and the Compose plugin, git, and Node.js 24 (for the CLI). Ports 80 and 443 must be open. |
| DNS | An `A` (and, if you use IPv6, `AAAA`) record for `syncora.marin.cr` pointing at the server. |
| PostgreSQL 16 | A database server the stack can reach. The installer creates the database and a dedicated, ordinary application role. Have an administrative login ready. |
| Google Cloud OAuth client | One "Web application" OAuth client serves both sign-in and Calendar. Set it up as in section 2. |
| Admin e-mail | The Google account that becomes the first administrator (`INITIAL_ADMIN_EMAIL`). |

## 2. Set up Google Cloud (once)

1. In Google Cloud Console, create a project (or reuse one).
2. Enable the **Google Calendar API** (APIs & Services → Library).
3. Configure the **OAuth consent screen**:
   - User type: External. The app can stay in "Testing" while only you use it; add your account as a test user.
   - Scopes: `openid`, `email`, `profile` and `https://www.googleapis.com/auth/calendar.app.created`.
   - `calendar.app.created` lets Syncora manage only the calendars it creates. It can never read or change your other calendars.
4. Create **Credentials → OAuth client ID → Web application** with these two **Authorized redirect URIs**:
   - `https://syncora.marin.cr/api/auth/google/callback` (sign-in)
   - `https://syncora.marin.cr/api/google/oauth/callback` (Calendar connection)
5. Keep the client ID and secret for the installer (`GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`).

## 3. Install

```bash
# The CLI (builds from source into ~/.syncora/app, shim in ~/.local/bin)
curl -fsSL https://raw.githubusercontent.com/marinoscar/syncora/main/install.sh | bash

# Check the server, then install
syncora deploy doctor
syncora deploy install --domain syncora.marin.cr --email <certificate e-mail>
```

The installer asks for the essential environment. Answer:

- `APP_URL=https://syncora.marin.cr`
- `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET`, from section 2.
- `GOOGLE_CALLBACK_URL=https://syncora.marin.cr/api/auth/google/callback`
- `INITIAL_ADMIN_EMAIL`
- The database host and administrative login.
- `SECRETS_ENCRYPTION_KEY`. Accept the generated value and keep a copy somewhere safe. It encrypts the stored Google tokens, so losing it means every user must reconnect Google.

Then the installer does the rest, in order:

- Builds the images and migrates the database.
- Seeds the roles and permissions.
- Starts the stack.
- Publishes the vhost and issues a Let's Encrypt certificate.
- Installs the **software-update runner** (`syncora deploy runner install`, systemd units). Admin-requested updates need it.

Useful flags:

| Flag | Use |
|---|---|
| `--staging` | Use a Let's Encrypt staging certificate while you work out DNS. |
| `--resume` | Continue from the step that failed. |
| `--non-interactive --answers-file <file>` | Install with no prompts. |
| `--show-credentials` | Print the generated database login once. |

You should see: `syncora deploy status` reports healthy, and `https://syncora.marin.cr` shows the sign-in page.

### On a server shared with other apps: host ports

Each app on the server publishes a few ports on `127.0.0.1`:
- `APP_BIND_PORT`: the port the shared proxy forwards to. Set it with `--port`.
- `GREPTIME_BIND_PG_PORT`: the telemetry database's SQL port, for SSH tunnels.

The defaults (`3535`, `14003`) are the same for every app built on the platform.

**What the installer does:**
- **Picks a free port** for every port variable that has no value yet, and says so: `Picked a free host port: GREPTIME_BIND_PG_PORT=14016 (14003 is held by …)`.
- **Keeps a value that is already in `.env`.** If another app's container publishes that port, the install stops and suggests a free port.

**Change a port:**
- **In the terminal UI:** edit the value in the install form.
- **From a shell:**
  ```bash
  syncora deploy install … --answer GREPTIME_BIND_PG_PORT=14016
  ```
- **With an older CLI** (platform before 0.1.0-next.46; update it with the install command in section 3), which ignores the answer: edit `/opt/infra/apps/syncora/repo/infra/compose/.env` directly, then re-run:
  ```bash
  sudo sed -i 's/^GREPTIME_BIND_PG_PORT=.*/GREPTIME_BIND_PG_PORT=14016/' /opt/infra/apps/syncora/repo/infra/compose/.env
  ```

**Find a free port.** List the ports other stacks already publish. `ss` misses a port that a stopped container still reserves, so ask Docker:
```bash
docker ps -a --format '{{.Names}} {{.Ports}}' | grep -o '127.0.0.1:[0-9]*' | sort -u
```

Never stop another app's container to free a port.

## 4. First sign-in and setup

1. Sign in with Google using the `INITIAL_ADMIN_EMAIL` account. To let other people sign in, add them under **Administration → Users → Allowlist**.
2. **Sources → Add**: create a source, for example "Work Outlook". The default policy is private:
   - Subjects become "Busy".
   - Locations are left out.
   - Private events show availability only.
   - Change any of these on the source's page.
3. **Settings → Google Calendar → Connect**: allow access. Syncora creates "Syncora — <source>" calendars on the first push.
4. **Settings → Personal access tokens**: create a token for the connector machine (for example, 365 days). It is shown once.
5. Open **Administration → Doctor** and run it. Every check should be green.

## 5. Point a connector at it

The connector sends a snapshot of the calendar to the API.

### Connect a Windows PC

On the PC whose Classic Outlook you want to sync, install the Windows connector: in the web app open **Sources**, the source, and the **Windows** tab of **Connector setup**, which links to the download and shows the install command with this server and the source id filled in. Guide: [docs/connector-windows.md](../connector-windows.md).

### Send snapshot files with the CLI

Without the Windows connector (another OS, a test, a script), the CLI sends snapshot files; the Windows connector's `-Test -Format Json -OutFile` writes one. On the connector machine:

```bash
export SYNCORA_SERVER_URL=https://syncora.marin.cr
export SYNCORA_TOKEN=pat_...            # the token from step 4
syncora sources list                    # find the source id
syncora snapshot validate snapshot.json # offline check against the contract
syncora snapshot push --source <id> snapshot.json
syncora status
```

A plain HTTP client works too:

```bash
curl -X POST https://syncora.marin.cr/api/sources/<id>/snapshots \
  -H "Authorization: Bearer $SYNCORA_TOKEN" -H 'Content-Type: application/json' \
  -H "Idempotency-Key: $(uuidgen)" --data @snapshot.json
```

How the server handles a snapshot:

- It rejects any field outside the contract, such as attendees, bodies or organizers.
- It deletes an event only after a `complete` snapshot whose window contains it.
- A complete snapshot with changes queues a push to Google at once. Scheduled pushes follow each source's interval (default 8 hours).

## 6. Update

**From the admin UI:** open **Administration → Software update**, choose the version, and start it. The runner on the host:

1. Backs up the database.
2. Pulls and builds.
3. Migrates.
4. Restarts the stack.
5. Verifies health.

The page shows each step.

**From the CLI (on the server):**

```bash
syncora deploy update           # the latest revision of the deployed branch
syncora deploy status
syncora deploy runner status    # the runner and its latest runs
```

To update the CLI itself, re-run the `install.sh` line.

## 7. AI assistants (optional)

MCP is off by default. To connect assistants:

1. Turn on **Administration → Syncora → MCP server**.
2. For Claude or ChatGPT, also do these in **Administration → OAuth clients**:
   1. Switch on "Let other apps connect with OAuth".
   2. Allow `claude.ai` and/or `chatgpt.com`.
3. In the assistant, add the connector URL `https://syncora.marin.cr/api/mcp`.

Tools, scopes and Claude Code setup: [docs/mcp.md](../mcp.md).

## 8. Troubleshooting

| Symptom | Check |
|---|---|
| Google page says "not configured" | `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` are missing in `infra/compose/.env`. Set them and run `syncora deploy update`. |
| Connect fails with `redirect_uri_mismatch` | The Calendar redirect URI from section 2, step 4 is missing from the OAuth client. |
| `?status=scope_missing` after connecting | The consent screen lacks `calendar.app.created`, or you unticked it. Reconnect. |
| `?status=no_refresh_token` | Remove Syncora under Google Account → Security → Third-party access, then connect again. |
| A source shows **Stale** | No snapshot for `staleAfterHours` (default 24). Check the connector machine and run `syncora runs <id>`. |
| The Windows connector does not send | On the PC, run `Get-SyncoraStatus.ps1` (its **Next step** line), then see [Troubleshooting](../../connectors/windows/README.md#troubleshooting). |
| Pushes fail with `GOOGLE_AUTH` | The grant was revoked. The user got a notification; reconnect on the Google page. |
| `syncora snapshot push` answers 401 | The token expired or was revoked. Create a new personal access token. |
| An MCP client gets 503 | The MCP server is off (section 7). |
| Install fails at `stack-ports-free` or `bind-port-owner` | Another app on the server publishes that port. Choose another one: see "On a server shared with other apps" in section 3. |

## 9. Roll back

- **Application:** `syncora deploy update --ref <previous tag or commit>` (or choose an earlier version in Software update).
- **Database:** Administration → Database Backup holds the backup taken before each update. Restoring one is described there.
- **The calendars in Google:** `syncora sync remove <source id> --yes` deletes the Syncora calendar of a source. Your own calendars are never touched.
