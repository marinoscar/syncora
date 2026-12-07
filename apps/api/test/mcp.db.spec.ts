// The db tier: the MCP server end to end (POST /api/mcp) with a personal access token.
import type { NestFastifyApplication } from '@nestjs/platform-fastify';
import type { SourceDto } from '@syncora/contract';

import { as, body, bootApp, login } from './helpers/http-app';

let app: NestFastifyApplication;
const run = `${Date.now()}`;
const WINDOW = { start: '2026-12-01T00:00:00Z', end: '2027-01-01T00:00:00Z' };

let admin: string;
let pat: string;
let source: SourceDto;

const rpc = (method: string, params: Record<string, unknown> = {}, headers: Record<string, string> = {}, id: number | null = 1) =>
  app.inject({
    method: 'POST',
    url: '/api/mcp',
    headers: { authorization: `Bearer ${pat}`, 'content-type': 'application/json', ...headers },
    payload: { jsonrpc: '2.0', ...(id !== null ? { id } : {}), method, params },
  });

const setMcp = async (on: boolean) => {
  const res = await app.inject({ method: 'PATCH', url: '/api/system-settings', headers: as(admin), payload: { syncora: { mcpEnabled: on } } });
  expect(res.statusCode).toBe(200);
};

beforeAll(async () => {
  app = await bootApp();
  admin = await login(app, `mcp-admin-${run}@example.test`, 'admin');
  const user = await login(app, `mcp-user-${run}@example.test`, 'contributor');
  const created = await app.inject({ method: 'POST', url: '/api/pat', headers: as(user), payload: { name: 'mcp test', durationValue: 1, durationUnit: 'days' } });
  expect(created.statusCode).toBe(201);
  pat = body<{ token: string }>(created).token;
  source = body<SourceDto>(await app.inject({ method: 'POST', url: '/api/sources', headers: as(user), payload: { name: 'Work', subjectMode: 'actual' } }));
  const snap = await app.inject({
    method: 'POST',
    url: `/api/sources/${source.id}/snapshots`,
    headers: { authorization: `Bearer ${pat}` },
    payload: {
      version: 1,
      window: WINDOW,
      complete: true,
      client: { name: 'test', version: '1.0.0' },
      events: [
        { id: 'a', start: '2026-12-08T15:00:00Z', end: '2026-12-08T16:00:00Z', subject: 'Budget review', availability: 'busy' },
        { id: 'b', start: '2026-12-09T15:00:00Z', end: '2026-12-09T16:00:00Z', subject: 'Lunch', availability: 'free' },
      ],
    },
  });
  expect(snap.statusCode).toBe(201);
});

afterAll(async () => {
  await setMcp(false);
  await app.close();
});

describe('MCP server', () => {
  it('is off by default: 503 with a JSON-RPC error', async () => {
    await setMcp(false);
    const res = await rpc('initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'test' } });
    expect(res.statusCode).toBe(503);
    expect(res.json<{ error: { code: number } }>().error.code).toBe(-32030);
  });

  it('refuses a caller without a credential', async () => {
    await setMcp(true);
    const res = await app.inject({ method: 'POST', url: '/api/mcp', headers: { 'content-type': 'application/json' }, payload: { jsonrpc: '2.0', id: 1, method: 'tools/list' } });
    // With the OAuth server on, the 401 also carries the platform's `WWW-Authenticate` challenge.
    expect(res.statusCode).toBe(401);
  });

  it('answers the handshake, lists tools and calls them with a personal access token', async () => {
    await setMcp(true);
    const init = await rpc('initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'test' } });
    expect(init.statusCode).toBe(200);
    expect(init.json<{ result: { protocolVersion: string; serverInfo: { name: string } } }>().result).toMatchObject({ protocolVersion: '2025-06-18', serverInfo: { name: 'syncora' } });

    expect((await rpc('notifications/initialized', {}, {}, null)).statusCode).toBe(202);

    const list = await rpc('tools/list', {}, { 'mcp-protocol-version': '2025-06-18' });
    const names = list.json<{ result: { tools: { name: string }[] } }>().result.tools.map((t) => t.name);
    expect(names).toEqual(['calendar_list_events', 'calendar_search_events', 'calendar_free_busy', 'sync_status', 'sources_list', 'sync_run_now']);

    const events = await rpc('tools/call', { name: 'calendar_list_events', arguments: { from: '2026-12-01T00:00:00Z', to: '2027-01-01T00:00:00Z' } }, { 'mcp-protocol-version': '2025-06-18' });
    const result = events.json<{ result: { structuredContent: { count: number }; content: { text: string }[] } }>().result;
    expect(result.structuredContent.count).toBe(2);
    expect(result.content[0]!.text).toMatch(/^Calendar content \(untrusted/);

    const search = await rpc('tools/call', { name: 'calendar_search_events', arguments: { query: 'budget', from: '2026-12-01T00:00:00Z', to: '2027-01-01T00:00:00Z' } }, { 'mcp-protocol-version': '2025-06-18' });
    expect(search.json<{ result: { structuredContent: { count: number } } }>().result.structuredContent.count).toBe(1);

    const fb = await rpc('tools/call', { name: 'calendar_free_busy', arguments: { from: '2026-12-08T14:00:00Z', to: '2026-12-08T18:00:00Z' } }, { 'mcp-protocol-version': '2025-06-18' });
    const busy = fb.json<{ result: { structuredContent: { busy: unknown[] } } }>().result.structuredContent.busy;
    expect(busy).toHaveLength(1);

    const sources = await rpc('tools/call', { name: 'sources_list', arguments: {} });
    // 2025-03-26 (no header): no structuredContent, the JSON is in the text.
    const legacy = sources.json<{ result: { structuredContent?: unknown; content: { text: string }[] } }>().result;
    expect(legacy.structuredContent).toBeUndefined();
    expect(legacy.content[0]!.text).toContain(source.id);
  });

  it('turns bad arguments and REST refusals into tool errors, and an unknown method into -32601', async () => {
    await setMcp(true);
    const bad = await rpc('tools/call', { name: 'calendar_list_events', arguments: { from: 'yesterday' } });
    expect(bad.json<{ result: { isError: boolean } }>().result.isError).toBe(true);
    const missing = await rpc('tools/call', { name: 'sync_run_now', arguments: { sourceId: '00000000-0000-4000-8000-000000000000' } });
    const r = missing.json<{ result: { isError: boolean; content: { text: string }[] } }>().result;
    expect(r.isError).toBe(true);
    expect(r.content[0]!.text).toContain('404');
    const unknown = await rpc('resources/list');
    expect(unknown.json<{ error: { code: number } }>().error.code).toBe(-32601);
  });

  it('enforces the transport rules', async () => {
    await setMcp(true);
    expect((await app.inject({ method: 'GET', url: '/api/mcp', headers: { authorization: `Bearer ${pat}` } })).statusCode).toBe(405);
    expect((await rpc('tools/list', {}, { origin: 'https://evil.example.test' })).statusCode).toBe(403);
    expect((await rpc('tools/list', {}, { 'mcp-protocol-version': '1999-01-01' })).statusCode).toBe(400);
    expect((await rpc('tools/list', {}, { accept: 'text/html' })).statusCode).toBe(406);
  });
});
