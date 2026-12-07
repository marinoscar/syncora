// The db tier: sources and field policies end to end, plus the host core
// around them (envelope, request ids, maintenance mode, API reference).
import type { NestFastifyApplication } from '@nestjs/platform-fastify';
import type { SourceDto } from '@syncora/contract';

import { as, body, bootApp, login } from './helpers/http-app';

let app: NestFastifyApplication;
const run = `${Date.now()}`;

beforeAll(async () => {
  app = await bootApp();
});

afterAll(async () => {
  await app?.close();
});

describe('sources, end to end', () => {
  it('refuses an anonymous caller', async () => {
    expect((await app.inject({ method: 'GET', url: '/api/sources' })).statusCode).toBe(401);
  });

  it('creates a source with the most private defaults, visible only to its owner', async () => {
    const alice = await login(app, `alice-${run}@example.test`, 'contributor');
    const bob = await login(app, `bob-${run}@example.test`, 'contributor');

    const created = await app.inject({ method: 'POST', url: '/api/sources', headers: as(alice), payload: { name: 'Work Outlook' } });
    expect(created.statusCode).toBe(201);
    const source = body<SourceDto>(created);
    expect(source).toMatchObject({
      name: 'Work Outlook',
      kind: 'outlook_desktop',
      status: 'active',
      subjectMode: 'generic',
      genericTitle: 'Busy',
      locationMode: 'omit',
      privateMode: 'availability_only',
      eventCount: 0,
      destinationCalendarId: null,
    });

    const mine = await app.inject({ method: 'GET', url: '/api/sources', headers: as(alice) });
    expect(body<SourceDto[]>(mine).map((s) => s.id)).toContain(source.id);
    const theirs = await app.inject({ method: 'GET', url: '/api/sources', headers: as(bob) });
    expect(body<SourceDto[]>(theirs).map((s) => s.id)).not.toContain(source.id);

    expect((await app.inject({ method: 'GET', url: `/api/sources/${source.id}`, headers: as(bob) })).statusCode).toBe(404);
    expect((await app.inject({ method: 'PATCH', url: `/api/sources/${source.id}`, headers: as(bob), payload: { name: 'x' } })).statusCode).toBe(404);
    expect((await app.inject({ method: 'DELETE', url: `/api/sources/${source.id}`, headers: as(bob) })).statusCode).toBe(404);
  });

  it('updates the field policy, pauses and resumes, and deletes', async () => {
    const owner = await login(app, `carol-${run}@example.test`, 'contributor');
    const id = body<SourceDto>(await app.inject({ method: 'POST', url: '/api/sources', headers: as(owner), payload: { name: 'Home' } })).id;

    const patched = await app.inject({
      method: 'PATCH',
      url: `/api/sources/${id}`,
      headers: as(owner),
      payload: { subjectMode: 'actual', locationMode: 'actual', genericTitle: 'Blocked', futureDays: 90, status: 'paused' },
    });
    expect(patched.statusCode).toBe(200);
    expect(body<SourceDto>(patched)).toMatchObject({ subjectMode: 'actual', locationMode: 'actual', genericTitle: 'Blocked', futureDays: 90, status: 'paused' });

    const window = await app.inject({ method: 'GET', url: `/api/sources/${id}/window`, headers: as(owner) });
    const w = body<{ start: string; end: string }>(window);
    expect(Date.parse(w.end) - Date.parse(w.start)).toBe((7 + 90 + 1) * 86_400_000);

    expect((await app.inject({ method: 'DELETE', url: `/api/sources/${id}`, headers: as(owner) })).statusCode).toBe(204);
    expect((await app.inject({ method: 'GET', url: `/api/sources/${id}`, headers: as(owner) })).statusCode).toBe(404);
  });

  it('answers 403 to a viewer writing and 400 to an invalid or unknown field', async () => {
    const viewer = await login(app, `vera-${run}@example.test`, 'viewer');
    expect((await app.inject({ method: 'GET', url: '/api/sources', headers: as(viewer) })).statusCode).toBe(200);
    expect((await app.inject({ method: 'POST', url: '/api/sources', headers: as(viewer), payload: { name: 'x' } })).statusCode).toBe(403);
    const writer = await login(app, `wes-${run}@example.test`, 'contributor');
    expect((await app.inject({ method: 'POST', url: '/api/sources', headers: as(writer), payload: { name: '' } })).statusCode).toBe(400);
    expect((await app.inject({ method: 'POST', url: '/api/sources', headers: as(writer), payload: { name: 'x', subjectMode: 'everything' } })).statusCode).toBe(400);
    expect((await app.inject({ method: 'POST', url: '/api/sources', headers: as(writer), payload: { name: 'x', mailbox: 'all' } })).statusCode).toBe(400);
  });

  it('accepts a personal access token', async () => {
    const owner = await login(app, `pat-${run}@example.test`, 'contributor');
    const created = await app.inject({ method: 'POST', url: '/api/pat', headers: as(owner), payload: { name: 'connector', durationValue: 30, durationUnit: 'days' } });
    expect(created.statusCode).toBe(201);
    const token = body<{ token: string }>(created).token;
    expect(token).toMatch(/^pat_/);
    expect((await app.inject({ method: 'POST', url: '/api/sources', headers: as(token), payload: { name: 'Via PAT' } })).statusCode).toBe(201);
  });

  it('wraps every success in the { data, meta } envelope and echoes the request id (the host core)', async () => {
    const writer = await login(app, `rid-${run}@example.test`, 'contributor');
    const res = await app.inject({ method: 'GET', url: '/api/sources', headers: { ...as(writer), 'x-request-id': `rid-${run}` } });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({ data: expect.any(Array), meta: { timestamp: expect.any(String) } });
    expect(res.headers['x-request-id']).toBe(`rid-${run}`);
  });

  it('holds traffic back during a maintenance window, lets the admin through, and closes it', async () => {
    const admin = await login(app, `ops-${run}@example.test`, 'admin');
    const writer = await login(app, `mia-${run}@example.test`, 'contributor');
    const open = await app.inject({ method: 'PUT', url: '/api/admin/maintenance', headers: as(admin), payload: { enabled: true, allowAdmins: true } });
    expect(open.statusCode).toBe(200);
    try {
      const blocked = await app.inject({ method: 'GET', url: '/api/sources', headers: as(writer) });
      expect(blocked.statusCode).toBe(503);
      expect((await app.inject({ method: 'GET', url: '/api/sources', headers: as(admin) })).statusCode).toBe(200);
    } finally {
      const closed = await app.inject({ method: 'PUT', url: '/api/admin/maintenance', headers: as(admin), payload: { enabled: false } });
      expect(closed.statusCode).toBe(200);
    }
    expect((await app.inject({ method: 'GET', url: '/api/sources', headers: as(writer) })).statusCode).toBe(200);
  });

  it('serves the API reference and its OpenAPI document', async () => {
    const document = await app.inject({ method: 'GET', url: '/api/openapi.json' });
    expect(document.statusCode).toBe(200);
    expect(Object.keys(document.json<{ paths: Record<string, unknown> }>().paths)).toEqual(
      expect.arrayContaining(['/api/sources', '/api/sources/{id}', '/api/admin/maintenance']),
    );
  });
});
