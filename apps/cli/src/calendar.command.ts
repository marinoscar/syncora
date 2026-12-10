import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';

import type { Command } from 'commander';
import type { CliCommandRegistration } from '@marinoscar/platform-cli/core';
import {
  describeIssues,
  snapshotSchema,
  type EventDto,
  type GoogleConnectionDto,
  type PushRunDto,
  type SnapshotRunDto,
  type SourceDto,
  type SourceWindowDto,
  type StatusDto,
} from '@syncora/contract';

import { ApiError } from '@marinoscar/platform-cli/api-client';

import { syncoraApi } from './syncora-api.js';

const out = (s: string): void => {
  process.stdout.write(`${s}\n`);
};
const json = (v: unknown): void => out(JSON.stringify(v, null, 2));

/** A date for a person: local time, minutes precision; `never` when absent. */
export function when(iso: string | null | undefined): string {
  if (!iso) return 'never';
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? iso : d.toISOString().replace('T', ' ').slice(0, 16) + 'Z';
}

/** One line per source, for `sources list` and `status`. */
export function sourceLine(s: SourceDto): string {
  const health = s.stale ? ' STALE' : '';
  return `${s.id}  ${s.name}  [${s.status}${health}]  events=${s.eventCount}  snapshot=${when(s.lastSnapshotAt)}  push=${when(s.lastPushAt)}${s.lastPushStatus ? ` (${s.lastPushStatus})` : ''}`;
}

export function snapshotLine(r: SnapshotRunDto): string {
  return `${when(r.createdAt)}  ${r.status}${r.complete ? '' : ' (partial)'}  received=${r.received} +${r.added} ~${r.updated} -${r.deleted} =${r.unchanged}${r.errorCode ? `  ${r.errorCode}` : ''}`;
}

export function pushLine(r: PushRunDto): string {
  return `${when(r.startedAt)}  ${r.trigger}  ${r.status}  created=${r.created} updated=${r.updated} deleted=${r.deleted} failed=${r.failed}${r.errorCode ? `  ${r.errorCode}` : ''}`;
}

export function eventLine(e: EventDto): string {
  const time = e.allDay ? `${e.start} (all day)` : `${when(e.start)} → ${when(e.end)}`;
  return `${time}  ${e.title}${e.location ? ` @ ${e.location}` : ''}  [${e.availability}${e.private ? ', private' : ''}]  ${e.pushState}`;
}

export function googleLines(g: GoogleConnectionDto): string[] {
  if (!g.configured) return ['Google: not configured on this deployment (GOOGLE_CLIENT_ID / GOOGLE_CLIENT_SECRET).'];
  if (!g.connected) return [`Google: ${g.status}${g.lastErrorCode ? ` (${g.lastErrorCode})` : ''}. Connect it in the web app: /google`];
  return [`Google: connected as ${g.accountEmail ?? 'unknown account'} since ${when(g.connectedAt)}`];
}

export function statusLines(s: StatusDto): string[] {
  const t = s.totals;
  return [
    ...googleLines(s.google),
    `Sources: ${t.sources} (${t.activeSources} active, ${t.staleSources} stale); events: ${t.events}; pending pushes: ${t.pendingPushes}`,
    ...s.sources.map(sourceLine),
  ];
}

/** A snapshot file (or `-` for stdin), parsed and checked against the contract the server enforces. */
export function readSnapshot(path: string, read: (p: string) => string = (p) => readFileSync(p === '-' ? 0 : p, 'utf8')): { ok: true; snapshot: unknown; events: number } | { ok: false; errors: string[] } {
  let raw: unknown;
  try {
    raw = JSON.parse(read(path));
  } catch (e) {
    return { ok: false, errors: [`not JSON: ${e instanceof Error ? e.message : String(e)}`] };
  }
  const parsed = snapshotSchema.safeParse(raw);
  if (!parsed.success) return { ok: false, errors: describeIssues(parsed.error) };
  return { ok: true, snapshot: raw, events: parsed.data.events.length };
}

/**
 * The server's refusal, readable: its code and its content-free `issues`
 * (`path: message` lines). Reads `details.issues` (the platform envelope) and
 * falls back to a top-level `issues`. Anything that is not an `ApiError` is
 * returned unchanged.
 */
export function explainRefusal(error: unknown): unknown {
  if (!(error instanceof ApiError)) return error;
  let issues: unknown = (error.details as { issues?: unknown } | undefined)?.issues;
  if (issues === undefined) {
    try {
      issues = (JSON.parse(error.rawBody ?? '') as { issues?: unknown }).issues;
    } catch {
      issues = undefined;
    }
  }
  const lines = Array.isArray(issues) ? issues.map((i) => (typeof i === 'string' ? i : JSON.stringify(i))) : [];
  const head = error.code ? `${error.serverMessage} [${error.code}]` : error.serverMessage;
  return new ApiError({
    status: error.status,
    serverMessage: lines.length ? `${head}\n  ${lines.join('\n  ')}` : head,
    code: error.code,
    details: error.details,
    method: error.method,
    url: error.url,
    structured: error.structured,
    rawBody: error.rawBody,
  });
}

/** A snapshot the contract refuses: nothing is sent, and the command exits non-zero. */
export class InvalidSnapshotError extends Error {
  constructor(readonly errors: string[]) {
    super(`The snapshot is invalid (nothing was sent):\n  ${errors.join('\n  ')}`);
  }
}

/** `--from` / `--to`: an ISO time, or a day offset such as `+7` or `-1` (days from now). */
export function parseWhen(v: string, now = Date.now()): string {
  const rel = /^([+-]\d{1,4})d?$/.exec(v.trim());
  if (rel) return new Date(now + Number(rel[1]) * 86_400_000).toISOString();
  const d = new Date(v);
  if (Number.isNaN(d.getTime())) throw new Error(`Not a time: ${v} (use ISO 8601, or +N / -N days)`);
  return d.toISOString();
}

const intOpt = (name: string) => (v: string) => {
  const n = Number(v);
  if (!Number.isInteger(n)) throw new Error(`--${name} must be an integer`);
  return n;
};

/**
 * Syncora's own commands: `sources`, `snapshot`, `runs`, `google`, `sync`,
 * `events`, `status`. Every command takes `--json`. Authentication is what
 * `syncora login` stored, or `SYNCORA_SERVER_URL` + `SYNCORA_TOKEN` (a
 * personal access token, the connector's credential).
 */
export const calendarCommands: CliCommandRegistration = (program: Command) => {
  const sources = program.command('sources').description('Calendar sources: list, create, show, pause, resume, policy');
  sources
    .command('list')
    .description('List your calendar sources with their health')
    .option('--json', 'print JSON')
    .action(async (o: { json?: boolean }) => {
      const list = await syncoraApi().get<SourceDto[]>('/sources');
      if (o.json) return json(list);
      if (list.length === 0) return out('No sources yet. Create one: syncora sources create "Work Outlook"');
      list.forEach((s) => out(sourceLine(s)));
    });
  sources
    .command('create <name>')
    .description('Create a source (private defaults: generic title, no location)')
    .option('--subject <mode>', 'generic | actual')
    .option('--title <text>', 'the generic title (default "Busy")')
    .option('--location <mode>', 'omit | actual')
    .option('--past-days <n>', 'days back the connector scans', intOpt('past-days'))
    .option('--future-days <n>', 'days ahead the connector scans', intOpt('future-days'))
    .option('--json', 'print JSON')
    .action(async (name: string, o: { subject?: string; title?: string; location?: string; pastDays?: number; futureDays?: number; json?: boolean }) => {
      const s = await syncoraApi().post<SourceDto>('/sources', {
        name,
        ...(o.subject ? { subjectMode: o.subject } : {}),
        ...(o.title ? { genericTitle: o.title } : {}),
        ...(o.location ? { locationMode: o.location } : {}),
        ...(o.pastDays !== undefined ? { pastDays: o.pastDays } : {}),
        ...(o.futureDays !== undefined ? { futureDays: o.futureDays } : {}),
      });
      if (o.json) return json(s);
      out(`Created ${s.name}: ${s.id}`);
      out(`Push snapshots with: syncora snapshot push --source ${s.id} snapshot.json`);
    });
  sources
    .command('show <id>')
    .description('One source: policy, window and health')
    .option('--json', 'print JSON')
    .action(async (id: string, o: { json?: boolean }) => {
      const api = syncoraApi();
      const [s, window] = await Promise.all([api.get<SourceDto>(`/sources/${id}`), api.get<SourceWindowDto>(`/sources/${id}/window`)]);
      if (o.json) return json({ ...s, window });
      out(sourceLine(s));
      out(`Policy: subject=${s.subjectMode} (title "${s.genericTitle}"), location=${s.locationMode}, private=${s.privateMode}`);
      out(`Window: ${window.start} → ${window.end} (past ${s.pastDays} days, future ${s.futureDays} days)`);
      out(`Push every ${s.pushIntervalMinutes} min; stale after ${s.staleAfterHours} h; destination: ${s.destinationCalendarName ?? 'not created yet'}`);
    });
  for (const [cmd, status] of [
    ['pause', 'paused'],
    ['resume', 'active'],
  ] as const) {
    sources
      .command(`${cmd} <id>`)
      .description(cmd === 'pause' ? 'Stop pushing this source to Google (snapshots are still accepted)' : 'Push this source to Google again')
      .option('--json', 'print JSON')
      .action(async (id: string, o: { json?: boolean }) => {
        const s = await syncoraApi().patch<SourceDto>(`/sources/${id}`, { status });
        if (o.json) return json(s);
        out(`${s.name}: ${s.status}`);
      });
  }
  sources
    .command('policy <id>')
    .description('Change the field policy and schedule of a source')
    .option('--subject <mode>', 'generic | actual')
    .option('--title <text>', 'the generic title')
    .option('--location <mode>', 'omit | actual')
    .option('--private <mode>', 'availability_only')
    .option('--past-days <n>', 'days back', intOpt('past-days'))
    .option('--future-days <n>', 'days ahead', intOpt('future-days'))
    .option('--push-interval <minutes>', 'minutes between scheduled pushes', intOpt('push-interval'))
    .option('--stale-after <hours>', 'hours without a snapshot before the source is stale', intOpt('stale-after'))
    .option('--json', 'print JSON')
    .action(async (id: string, o: Record<string, string | number | boolean | undefined>) => {
      const patch: Record<string, unknown> = {};
      if (o.subject) patch.subjectMode = o.subject;
      if (o.title) patch.genericTitle = o.title;
      if (o.location) patch.locationMode = o.location;
      if (o.private) patch.privateMode = o.private;
      if (o.pastDays !== undefined) patch.pastDays = o.pastDays;
      if (o.futureDays !== undefined) patch.futureDays = o.futureDays;
      if (o.pushInterval !== undefined) patch.pushIntervalMinutes = o.pushInterval;
      if (o.staleAfter !== undefined) patch.staleAfterHours = o.staleAfter;
      if (Object.keys(patch).length === 0) throw new Error('Nothing to change: pass at least one option (see --help)');
      const s = await syncoraApi().patch<SourceDto>(`/sources/${id}`, patch);
      if (o.json) return json(s);
      out(`Updated ${s.name}: subject=${s.subjectMode}, location=${s.locationMode}, window -${s.pastDays}/+${s.futureDays} days, push every ${s.pushIntervalMinutes} min`);
    });
  sources
    .command('delete <id>')
    .description('Delete a source and the events Syncora holds for it (run `sync remove` first to clean Google)')
    .action(async (id: string) => {
      await syncoraApi().delete(`/sources/${id}`);
      out('Deleted.');
    });

  const snapshot = program.command('snapshot').description('Submit or check calendar snapshots (what a connector sends)');
  snapshot
    .command('validate <file>')
    .description('Check a snapshot file against the contract, offline (use - for stdin)')
    .option('--json', 'print JSON')
    .action((file: string, o: { json?: boolean }) => {
      const r = readSnapshot(file);
      if (o.json) json(r.ok ? { ok: true, events: r.events } : r);
      else if (r.ok) out(`Valid: ${r.events} event(s).`);
      if (!r.ok) throw new InvalidSnapshotError(r.errors);
    });
  snapshot
    .command('push <file>')
    .description('Validate a snapshot file, then submit it to a source (use - for stdin)')
    .requiredOption('--source <id>', 'the source id')
    .option('--idempotency-key <key>', 'reuse a key to make a retry safe (default: a new one)')
    .option('--json', 'print JSON')
    .action(async (file: string, o: { source: string; idempotencyKey?: string; json?: boolean }) => {
      const r = readSnapshot(file);
      if (!r.ok) throw new InvalidSnapshotError(r.errors);
      const key = o.idempotencyKey ?? randomUUID();
      const run = await syncoraApi()
        .post<SnapshotRunDto>(`/sources/${o.source}/snapshots`, r.snapshot, { headers: { 'idempotency-key': key } })
        .catch((e: unknown) => {
          throw explainRefusal(e);
        });
      if (o.json) return json(run);
      out(snapshotLine(run));
      if (run.pushJobId) out(`Push to Google queued (job ${run.pushJobId}).`);
    });

  program
    .command('runs <sourceId>')
    .description('Snapshot and push history of a source')
    .option('--pushes', 'only pushes')
    .option('--snapshots', 'only snapshots')
    .option('--json', 'print JSON')
    .action(async (id: string, o: { pushes?: boolean; snapshots?: boolean; json?: boolean }) => {
      const api = syncoraApi();
      const wantSnap = !o.pushes || o.snapshots;
      const wantPush = !o.snapshots || o.pushes;
      const [snaps, pushes] = await Promise.all([
        wantSnap ? api.get<SnapshotRunDto[]>(`/sources/${id}/snapshots`) : Promise.resolve([]),
        wantPush ? api.get<PushRunDto[]>(`/sources/${id}/pushes`) : Promise.resolve([]),
      ]);
      if (o.json) return json({ snapshots: snaps, pushes });
      if (wantSnap) {
        out('Snapshots:');
        snaps.length ? snaps.forEach((r) => out(`  ${snapshotLine(r)}`)) : out('  none');
      }
      if (wantPush) {
        out('Pushes:');
        pushes.length ? pushes.forEach((r) => out(`  ${pushLine(r)}`)) : out('  none');
      }
    });

  const google = program.command('google').description('The Google Calendar connection');
  google
    .command('status')
    .description('Whether Google Calendar is connected')
    .option('--json', 'print JSON')
    .action(async (o: { json?: boolean }) => {
      const g = await syncoraApi().get<GoogleConnectionDto>('/google');
      if (o.json) return json(g);
      googleLines(g).forEach(out);
    });
  google
    .command('connect')
    .description('Print the Google consent link to open in a browser')
    .option('--json', 'print JSON')
    .action(async (o: { json?: boolean }) => {
      const { url } = await syncoraApi().post<{ url: string }>('/google/connect');
      if (o.json) return json({ url });
      out('Open this link to allow Syncora to manage the calendars it creates:');
      out(url);
    });
  google
    .command('disconnect')
    .description('Revoke Syncora\'s Google access (the calendars it created stay in Google)')
    .action(async () => {
      await syncoraApi().post('/google/disconnect');
      out('Disconnected.');
    });

  const sync = program.command('sync').description('Push to Google');
  sync
    .command('now <sourceId>')
    .description('Queue a push of a source to Google now')
    .option('--json', 'print JSON')
    .action(async (id: string, o: { json?: boolean }) => {
      const r = await syncoraApi().post<{ queued: boolean; reason: string | null; jobId: string | null }>(`/sources/${id}/sync`);
      if (o.json) return json(r);
      out(r.queued ? `Queued (job ${r.jobId}). Follow it with: syncora runs ${id} --pushes` : `Not queued: ${r.reason ?? 'unknown reason'}`);
    });
  sync
    .command('remove <sourceId>')
    .description('Delete the Google calendar Syncora created for a source and pause the source')
    .option('--delete-source', 'also delete the source')
    .option('--yes', 'do not ask')
    .action(async (id: string, o: { deleteSource?: boolean; yes?: boolean }) => {
      if (!o.yes) throw new Error('This deletes the Syncora calendar in Google. Run again with --yes to confirm.');
      await syncoraApi().post(`/sources/${id}/remove-synced`, undefined, { query: { deleteSource: o.deleteSource ? 'true' : 'false' } });
      out('Queued: the Syncora calendar will be removed from Google.');
    });

  program
    .command('events')
    .description('Synchronized events in a range (as stored, after the field policy)')
    .option('--from <when>', 'ISO time or day offset (default -1)', '-1')
    .option('--to <when>', 'ISO time or day offset (default +7)', '+7')
    .option('--source <id>', 'only this source')
    .option('-q, --query <text>', 'title or location contains')
    .option('--limit <n>', 'most events (default 200)', intOpt('limit'))
    .option('--json', 'print JSON')
    .action(async (o: { from: string; to: string; source?: string; query?: string; limit?: number; json?: boolean }) => {
      const events = await syncoraApi().get<EventDto[]>('/events', {
        query: { from: parseWhen(o.from), to: parseWhen(o.to), sourceId: o.source, q: o.query, limit: o.limit },
      });
      if (o.json) return json(events);
      events.length ? events.forEach((e) => out(eventLine(e))) : out('No events in that range.');
    });

  program
    .command('status')
    .description('Google connection, sources and their health')
    .option('--json', 'print JSON')
    .action(async (o: { json?: boolean }) => {
      const s = await syncoraApi().get<StatusDto>('/status');
      if (o.json) return json(s);
      statusLines(s).forEach(out);
    });
};
