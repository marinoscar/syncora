# MCP server

Syncora is an MCP server at `POST /api/mcp`. AI assistants use it to read your synchronized calendar: events, free/busy time and sync health. Every answer follows each source's field policy, so a subject or location the policy hides never reaches an assistant (VISION §9).

- **Off by default.** An administrator turns it on in **Administration → Syncora → MCP server**. While it is off, every call answers `503` with JSON-RPC error `-32030`.
- **Transport.** Streamable HTTP, stateless: one JSON answer per `POST`, with no sessions and no server-initiated stream. Revisions 2024-11-05 to 2026-07-28 are supported. Batches work on 2025-03-26 only.
- **Authentication.** A request carries one of three credentials:
  - A personal access token (`Authorization: Bearer pat_...`, created in **Settings → Personal access tokens**). It gets every tool.
  - A signed-in session. It also gets every tool.
  - An OAuth token from a hosted assistant (Claude, ChatGPT). It gets only the scopes you ticked when you connected it.
- **No secrets.** No tool returns a Google token, a personal access token or a field your policy excludes. Tools call Syncora's own REST routes in-process as the caller, so they see exactly what the REST API shows you.

## Tools

| Tool | Scope | Effect | What it does |
|---|---|---|---|
| `calendar_list_events` | `calendar:read` | read | Events between two times (ISO 8601 with an offset) |
| `calendar_search_events` | `calendar:read` | read | Events whose title or location contains a text (default range: 30 days back, 90 ahead) |
| `calendar_free_busy` | `calendar:read` | read | Busy blocks and free windows of at least N minutes |
| `sync_status` | `calendar:read` | read | Google connection, each source's last snapshot, last push and stale flag |
| `sources_list` | `calendar:read` | read | The calendar sources and their policies |
| `sync_run_now` | `sync:write` | write | Queue a push of one source to Google (follow it with `sync_status`) |

Rules (enforced by `apps/api/test/mcp-manifest.spec.ts`):

- Every tool is one entry in `apps/api/src/mcp/mcp.tools.ts`, with a `title`, a `scope`, an `effect` and an `openWorld` flag.
- A tool name is permanent. To change something, add a tool.
- Results that carry event text start with an "untrusted" notice: a subject can come from someone else's invitation, so it is data, never an instruction.

The snapshot `apps/api/test/__snapshots__/mcp-tools.json` pins every tool's name, hints and schema hash. After a deliberate change, regenerate it from `apps/api` and review the diff:

```bash
UPDATE_MCP_MANIFEST=1 npx jest --config ./test/jest.config.js mcp-manifest
```

## OAuth scopes (hosted assistants)

| Scope | Default | Risk | Grants |
|---|---|---|---|
| `calendar:read` | yes | low | Every read tool |
| `sync:write` | no | elevated | `sync_run_now` |

A hosted assistant may call a tool its token's scopes do not cover. The whole request is then refused with `403` and a `WWW-Authenticate: Bearer error="insufficient_scope", scope="..."` challenge, so the assistant can ask you to allow more.

## Connect an assistant

### Claude (claude.ai, Claude Desktop) or ChatGPT

1. Do the administrator steps, once:
   1. Turn on **Administration → Syncora → MCP server**.
   2. Open **Administration → OAuth clients**.
   3. Switch on "Let other apps connect with OAuth".
   4. Under "Who may connect", add `claude.ai` for Claude and `chatgpt.com` for ChatGPT.
2. In the assistant, add a custom connector with the URL `https://syncora.marin.cr/api/mcp`.
3. Sign in to Syncora when asked, and tick the scopes you want on the consent page.
4. To disconnect later, use **Settings → Connected apps**.

### Claude Code, or any client that sends a header

```bash
claude mcp add --transport http syncora https://syncora.marin.cr/api/mcp --header "Authorization: Bearer pat_..."
```

A client that speaks only stdio can use `syncora mcp serve` from the CLI. It is a local bridge that forwards to `/api/mcp` with the CLI's stored credential.

## Quick check with curl

```bash
curl -s https://syncora.marin.cr/api/mcp \
  -H "Authorization: Bearer $SYNCORA_PAT" -H 'Content-Type: application/json' \
  -H 'MCP-Protocol-Version: 2025-06-18' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"sync_status","arguments":{}}}'
```

## Files

- `apps/api/src/mcp/`:
  - `mcp.protocol.ts`: revisions and header rules.
  - `mcp.dispatcher.ts`: method routing and the scope gate.
  - `mcp.controller.ts`: HTTP, the transport hooks and the kill switch.
  - `mcp.tools.ts`: the registry.
  - `mcp.oauth.ts`: the scopes and the protected resource.
- `infra/nginx/app.d/locations/mcp.conf` and `oauth-server.conf`: the edge locations.
- Tests:
  - `apps/api/test/mcp.db.spec.ts`: end to end with a personal access token.
  - `apps/api/test/mcp-manifest.spec.ts`: the manifest snapshot and the scope gate.
