import { PassThrough } from 'node:stream';

import { createCli } from '@marinoscar/platform-cli';
import { ApiClient, ApiError } from '@marinoscar/platform-cli/api-client';
import { resetCliForTests } from '@marinoscar/platform-cli/testing';
import { Command } from 'commander';
import type { SourceDto } from '@syncora/contract';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { APP_CLI_OPTIONS } from './app.js';
import { InvalidSnapshotError, calendarCommands, explainRefusal, parseWhen, readSnapshot, sourceLine } from './calendar.command.js';
import { mcpHeaders, serveMcpStdio } from './mcp.command.js';
import { setSyncoraApiFactory } from './syncora-api.js';

const SNAPSHOT = {
  version: 1,
  window: { start: '2026-12-01T00:00:00Z', end: '2027-01-01T00:00:00Z' },
  complete: true,
  client: { name: 'test', version: '1' },
  events: [{ id: 'a', start: '2026-12-08T15:00:00Z', end: '2026-12-08T16:00:00Z', subject: 'Review', availability: 'busy' }],
};

interface Call {
  method: string;
  url: string;
  headers: Record<string, string>;
  body: unknown;
}

/** A fake API: records each call and answers from `routes` (`METHOD /path` → body), in the `{ data }` envelope. */
function fakeApi(routes: Record<string, unknown>): Call[] {
  const calls: Call[] = [];
  const fetch = (async (input: string | URL, init?: RequestInit) => {
    const url = new URL(String(input));
    const method = init?.method ?? 'GET';
    calls.push({ method, url: `${url.pathname}${url.search}`, headers: Object.fromEntries(new Headers(init?.headers).entries()), body: init?.body ? JSON.parse(String(init.body)) : undefined });
    const key = `${method} ${url.pathname.replace(/^\/api/, '')}`;
    if (!(key in routes)) return new Response(JSON.stringify({ message: 'not found' }), { status: 404, headers: { 'content-type': 'application/json' } });
    return new Response(JSON.stringify({ data: routes[key] }), { status: 200, headers: { 'content-type': 'application/json' } });
  }) as typeof globalThis.fetch;
  setSyncoraApiFactory(() => new ApiClient({ baseUrl: 'https://syncora.example.test/api', token: 'pat_test', fetch }));
  return calls;
}

async function run(...argv: string[]): Promise<string> {
  const program = new Command().exitOverride();
  calendarCommands(program);
  const lines: string[] = [];
  const spy = vi.spyOn(process.stdout, 'write').mockImplementation((s: string | Uint8Array) => {
    lines.push(String(s));
    return true;
  });
  try {
    await program.parseAsync(['node', 'syncora', ...argv]);
  } finally {
    spy.mockRestore();
  }
  return lines.join('');
}

const source = { id: '11111111-1111-4111-8111-111111111111', name: 'Work', status: 'active', stale: true, eventCount: 3, lastSnapshotAt: null, lastPushAt: null, lastPushStatus: null } as SourceDto;

// The API client reads the CLI identity (its User-Agent).
resetCliForTests();
createCli(APP_CLI_OPTIONS);

afterEach(() => setSyncoraApiFactory(null));

describe('snapshot files', () => {
  it('accepts a valid snapshot and names every refused field', () => {
    expect(readSnapshot('x', () => JSON.stringify(SNAPSHOT))).toEqual({ ok: true, snapshot: SNAPSHOT, events: 1 });
    const bad = readSnapshot('x', () => JSON.stringify({ ...SNAPSHOT, events: [{ ...SNAPSHOT.events[0], attendees: ['someone'] }] }));
    expect(bad.ok).toBe(false);
    expect(!bad.ok && bad.errors.join(' ')).toContain('attendees');
    expect(readSnapshot('x', () => '{not json').ok).toBe(false);
  });

  it('parses ISO times and day offsets', () => {
    const now = Date.parse('2026-12-07T00:00:00Z');
    expect(parseWhen('+7', now)).toBe('2026-12-14T00:00:00.000Z');
    expect(parseWhen('-1d', now)).toBe('2026-12-06T00:00:00.000Z');
    expect(parseWhen('2026-12-08T10:00:00-06:00')).toBe('2026-12-08T16:00:00.000Z');
    expect(() => parseWhen('tomorrow')).toThrow(/Not a time/);
  });
});

describe('a refused snapshot', () => {
  const refusal = (body: unknown) =>
    ApiError.fromBody({ status: 400, statusText: 'Bad Request', rawBody: JSON.stringify(body), method: 'POST', url: 'https://syncora.example.test/api/sources/x/snapshots' });

  it('shows the code and the issues from details.issues', () => {
    const e = explainRefusal(refusal({ statusCode: 400, code: 'INVALID_SNAPSHOT', message: 'Invalid snapshot', details: { issues: ['events.0.attendees: Unrecognized key'] } })) as Error;
    expect(e.message).toContain('INVALID_SNAPSHOT');
    expect(e.message).toContain('events.0.attendees: Unrecognized key');
  });

  it('falls back to a top-level issues list and keeps the code', () => {
    const e = explainRefusal(refusal({ code: 'INVALID_SNAPSHOT', message: 'Invalid snapshot', issues: ['window: Required'] })) as Error;
    expect(e.message).toContain('[INVALID_SNAPSHOT]');
    expect(e.message).toContain('window: Required');
  });

  it('leaves other errors alone', () => {
    const other = new Error('boom');
    expect(explainRefusal(other)).toBe(other);
  });
});

describe('commands against a fake API', () => {
  let file: string;
  beforeEach(async () => {
    const { writeFileSync, mkdtempSync } = await import('node:fs');
    const { join } = await import('node:path');
    const { tmpdir } = await import('node:os');
    file = join(mkdtempSync(join(tmpdir(), 'syncora-cli-')), 'snapshot.json');
    writeFileSync(file, JSON.stringify(SNAPSHOT));
  });

  it('lists sources with their health', async () => {
    fakeApi({ 'GET /sources': [source] });
    const text = await run('sources', 'list');
    expect(text).toContain(sourceLine(source));
    expect(text).toContain('STALE');
  });

  it('pushes a validated snapshot with an idempotency key', async () => {
    const calls = fakeApi({ [`POST /sources/${source.id}/snapshots`]: { status: 'applied', complete: true, received: 1, added: 1, updated: 0, deleted: 0, unchanged: 0, createdAt: '2026-12-07T00:00:00Z', pushJobId: 'job-1' } });
    const text = await run('snapshot', 'push', file, '--source', source.id, '--idempotency-key', 'k-1');
    expect(calls[0]).toMatchObject({ method: 'POST', url: `/api/sources/${source.id}/snapshots`, body: SNAPSHOT });
    expect(calls[0]!.headers['idempotency-key']).toBe('k-1');
    expect(calls[0]!.headers.authorization).toBe('Bearer pat_test');
    expect(text).toContain('Push to Google queued (job job-1)');
  });

  it('sends nothing when the snapshot is invalid', async () => {
    const { writeFileSync } = await import('node:fs');
    writeFileSync(file, JSON.stringify({ ...SNAPSHOT, events: [{ ...SNAPSHOT.events[0], body: 'secret' }] }));
    const calls = fakeApi({});
    await expect(run('snapshot', 'push', file, '--source', source.id)).rejects.toBeInstanceOf(InvalidSnapshotError);
    expect(calls).toHaveLength(0);
  });

  it('prints JSON with --json', async () => {
    fakeApi({ 'GET /status': { google: { connected: false, configured: true, status: 'disconnected' }, sources: [], totals: { sources: 0, activeSources: 0, staleSources: 0, events: 0, pendingPushes: 0 } } });
    const parsed = JSON.parse(await run('status', '--json')) as { totals: { sources: number } };
    expect(parsed.totals.sources).toBe(0);
  });

  it('refuses to remove synced events without --yes', async () => {
    const calls = fakeApi({});
    await expect(run('sync', 'remove', source.id)).rejects.toThrow(/--yes/);
    expect(calls).toHaveLength(0);
  });
});

describe('mcp serve', () => {
  it('adds the negotiated version after initialize and forwards each answer as one line', async () => {
    const sent: { headers: Record<string, string>; body: string }[] = [];
    const fetch = (async (_url: string | URL, init?: RequestInit) => {
      sent.push({ headers: Object.fromEntries(new Headers(init?.headers).entries()), body: String(init?.body) });
      const msg = JSON.parse(String(init?.body)) as { id?: number; method: string };
      if (msg.id === undefined) return new Response(null, { status: 202 });
      const result = msg.method === 'initialize' ? { protocolVersion: '2025-06-18' } : { tools: [] };
      return new Response(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result }), { status: 200 });
    }) as typeof globalThis.fetch;
    const input = new PassThrough();
    const output = new PassThrough();
    const lines: string[] = [];
    output.on('data', (c: Buffer) => lines.push(...c.toString().split('\n').filter(Boolean)));
    const done = serveMcpStdio({ input, output, fetch, credentials: { apiBaseUrl: 'https://syncora.example.test/api', token: 'pat_test' } });
    input.write(`${JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-06-18' } })}\n`);
    await new Promise((r) => setTimeout(r, 20));
    input.write(`${JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' })}\n`);
    input.write(`${JSON.stringify({ jsonrpc: '2.0', id: 2, method: 'tools/list' })}\n`);
    input.end();
    await done;
    expect(lines).toHaveLength(2);
    expect(sent[0]!.headers['mcp-protocol-version']).toBeUndefined();
    expect(sent[2]!.headers['mcp-protocol-version']).toBe('2025-06-18');
    expect(sent[2]!.headers.authorization).toBe('Bearer pat_test');
  });

  it('sends the 2026-07-28 headers from _meta', () => {
    expect(mcpHeaders({ method: 'tools/call', params: { name: 'sync_status', _meta: { 'io.modelcontextprotocol/protocolVersion': '2026-07-28' } } }, null)).toEqual({
      'mcp-protocol-version': '2026-07-28',
      'mcp-method': 'tools/call',
      'mcp-name': 'sync_status',
    });
  });
});
