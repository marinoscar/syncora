# Connector API

What a connector (the `syncora` CLI, or the [Windows connector](connector-windows.md)) calls. Every route is under `/api`; successes are wrapped as `{ "data": ..., "meta": ... }`. A connector authenticates with a personal access token (PAT): `Authorization: Bearer pat_...`. The token needs `calendar:write`, which the contributor and organization admin roles carry.

Only ids, names, dates, counts and codes appear in responses, logs and errors. Event content never does.

## 1. The session call

`GET /api/connector/session?sourceId=<uuid>`: one cheap call to check the token and learn what to scan.

```json
{
  "data": {
    "user": { "id": "…", "displayName": "Person A" },
    "credential": { "kind": "personal_access_token", "expiresAt": "2027-01-09T18:00:00.000Z" },
    "source": {
      "id": "…", "name": "Work Outlook", "status": "active",
      "window": { "start": "2026-12-03T00:00:00.000Z", "end": "2027-02-09T00:00:00.000Z" },
      "policy": { "subjectMode": "generic", "genericTitle": "Busy", "locationMode": "omit", "privateMode": "availability_only" }
    },
    "server": { "version": "0.2.0", "maxSnapshotEvents": 3000, "maxWindowDays": 400, "snapshotVersion": 1 }
  }
}
```

- `credential.kind` is `personal_access_token`, `session` (a browser session), `oauth` or `node`. `expiresAt` is the PAT's own expiry; it is `null` for the other kinds. The token and its hash are never returned.
- `source.window` is `[today - pastDays, today + futureDays + 1)` in UTC, the window to scan now. Use exactly this window in the snapshot.
- `source.policy` is the field policy the server will re-apply. Send a subject or location only when the policy allows it; the server never stores one it excludes.
- `status` is `active` or `paused`. A paused source still accepts snapshots but is not pushed to Google.
- Errors: `401` invalid, expired or revoked token; `403` the token lacks `calendar:write`; `400` `sourceId` missing or not a UUID; `404` unknown source or another user's.

## 2. The snapshot JSON Schema

`GET /api/connector/snapshot.schema.json` (no authentication, `application/schema+json`) is the same contract as the server's, as a JSON Schema (draft 2020-12). The committed copy is `packages/contract/schema/snapshot.schema.json`, regenerated with `npm run schema --workspace=@syncora/contract`; a test fails when it is stale.

It rejects unknown fields (`additionalProperties: false`): `attendees`, `organizer`, `body`, `attachments` and conferencing data are never accepted. A JSON Schema cannot express a few rules, which the server still enforces and answers `400 INVALID_SNAPSHOT` for:

- `start`/`end` are `YYYY-MM-DD` for an all-day event and an ISO date-time with an offset otherwise; `end` is not before `start`.
- Event ids are unique within a snapshot.
- `window.end` is after `window.start`, and the window is at most `maxWindowDays` days.

## 3. The snapshot request

`POST /api/sources/:id/snapshots`

| Header | |
|---|---|
| `Authorization: Bearer pat_...` | required |
| `Content-Type: application/json` | required |
| `Idempotency-Key` | optional, 8-128 characters of `[A-Za-z0-9._:-]`. A repeated key returns the first result with `status: "replayed"` and applies nothing. Send a new key per snapshot, the same key on a retry. |

Body (the schema above):

```json
{
  "version": 1,
  "window": { "start": "2026-12-03T00:00:00Z", "end": "2027-02-09T00:00:00Z" },
  "complete": true,
  "generatedAt": "2026-12-10T15:00:00Z",
  "client": { "name": "syncora-connector", "version": "0.1.0" },
  "events": [
    { "id": "opaque-id", "start": "2026-12-08T09:00:00-06:00", "end": "2026-12-08T10:00:00-06:00", "availability": "busy" }
  ]
}
```

`complete` is `true` only when the connector read every event of the source in the window without error; only a complete snapshot can delete events, and only those inside its window. At most `maxSnapshotEvents` events; the request body is limited to 2 MiB.

Response `201`, `data`:

| Field | Meaning |
|---|---|
| `id`, `sourceId` | the snapshot run and its source |
| `status` | `applied`, or `replayed` for a repeated `Idempotency-Key` |
| `complete`, `windowStart`, `windowEnd` | as submitted |
| `received`, `added`, `updated`, `deleted`, `unchanged` | counts after reconciliation |
| `clientName`, `clientVersion`, `errorCode`, `createdAt` | diagnostics |
| `pushJobId` | the push enqueued for Google, or `null` (no destination, paused source or nothing changed) |

## 4. Responses and the connector's exit codes

| Exit code | Meaning | Server response |
|---|---|---|
| 0 | Success | `200` (session), `201` (snapshot applied or replayed) |
| 2 | Configuration | Not a server response: missing or malformed local config, no `sourceId`, an unreadable token file |
| 3 | Token | `401`: invalid, expired or revoked token. Make a new PAT in the web app |
| 4 | Outlook | Not a server response: Outlook is not installed, not running or unreadable |
| 5 | Server unreachable | A network error, `5xx` (including `503` during maintenance) or `429`. Retry later with the same `Idempotency-Key` |
| 6 | Refused | A `4xx` other than `401`/`429`: `400 INVALID_SNAPSHOT` (body shape, with content-free `issues`), `400 INVALID_IDEMPOTENCY_KEY`, `400` for a malformed `sourceId`, `403` the token lacks `calendar:write`, `404` unknown source or another user's, `413` the body exceeds 2 MiB. Do not retry unchanged |
| 7 | Already running | Not a server response: another connector run holds the local lock |
| 8 | Partial | The snapshot was accepted (`201`) but the connector read only part of the calendar and sent `complete: false`. Nothing was deleted |

The server does not return `422`; validation failures are `400`. An error body is the platform envelope `{ "statusCode", "code", "message", "details"?, "timestamp", "path" }`. For `INVALID_SNAPSHOT`, `details.issues` lists `path: message` lines only (never a submitted value):

```json
{
  "statusCode": 400,
  "code": "INVALID_SNAPSHOT",
  "message": "Invalid snapshot",
  "details": { "issues": ["events.0.attendees: Unrecognized key"] },
  "timestamp": "2026-12-10T12:00:00.000Z",
  "path": "/api/sources/<sourceId>/snapshots"
}
```

A malformed `Idempotency-Key` answers `400` with `"code": "INVALID_IDEMPOTENCY_KEY"` and no `details`. Clients read `code` and `details.issues`.
