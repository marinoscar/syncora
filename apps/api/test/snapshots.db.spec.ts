// The db tier: snapshot ingest and reconciliation end to end (VISION §6, §7).
import type { NestFastifyApplication } from '@nestjs/platform-fastify';
import type { EventDto, FreeBusyDto, SnapshotRunDto, SourceDto, StatusDto } from '@syncora/contract';

import { PrismaService } from '../src/prisma/prisma.service';
import { as, body, bootApp, login } from './helpers/http-app';

let app: NestFastifyApplication;
const run = `${Date.now()}`;
const WINDOW = { start: '2026-12-01T00:00:00Z', end: '2027-01-01T00:00:00Z' };
const RANGE = 'from=2026-11-01T00:00:00Z&to=2027-03-01T00:00:00Z';

const ev = (id: string, day: number, extra: Record<string, unknown> = {}) => ({
  id,
  start: `2026-12-${String(day).padStart(2, '0')}T15:00:00Z`,
  end: `2026-12-${String(day).padStart(2, '0')}T16:00:00Z`,
  subject: `Subject ${id}`,
  location: 'Room 4, https://meet.example.test/abc',
  availability: 'busy',
  ...extra,
});
const snap = (events: unknown[], complete = true, window = WINDOW) => ({ version: 1, window, complete, client: { name: 'test', version: '1.0.0' }, events });

async function setup(name: string, policy: Record<string, unknown> = {}) {
  const token = await login(app, `${name}-${run}@example.test`, 'contributor');
  const source = body<SourceDto>(await app.inject({ method: 'POST', url: '/api/sources', headers: as(token), payload: { name, ...policy } }));
  const push = (payload: unknown, headers: Record<string, string> = {}) =>
    app.inject({ method: 'POST', url: `/api/sources/${source.id}/snapshots`, headers: { ...as(token), ...headers }, payload: payload as object });
  const events = async () => body<EventDto[]>(await app.inject({ method: 'GET', url: `/api/events?${RANGE}&sourceId=${source.id}`, headers: as(token) }));
  return { token, source, push, events };
}

beforeAll(async () => {
  app = await bootApp();
});

afterAll(async () => {
  await app?.close();
});

describe('snapshot ingest, end to end', () => {
  it('stores a snapshot with the default (private) policy: no subject, no location', async () => {
    const { push, events } = await setup('defaults');
    const res = await push(snap([ev('a', 8), ev('b', 9)]));
    expect(res.statusCode).toBe(201);
    expect(body<SnapshotRunDto>(res)).toMatchObject({ status: 'applied', received: 2, added: 2, updated: 0, deleted: 0, complete: true, pushJobId: null });
    const stored = await events();
    expect(stored).toHaveLength(2);
    expect(stored.every((e) => e.subject === null && e.location === null && e.title === 'Busy')).toBe(true);
    const rows = await app.get(PrismaService).calendarEvent.findMany({ where: { externalId: { in: ['a', 'b'] }, source: { name: 'defaults' } } });
    expect(rows.every((r) => r.subject === null && r.location === null)).toBe(true);
  });

  it('re-applies an opted-in policy: subject kept, location cleaned, private events availability-only', async () => {
    const { push, events } = await setup('optin', { subjectMode: 'actual', locationMode: 'actual' });
    await push(snap([ev('a', 8), ev('p', 9, { private: true })]));
    const stored = await events();
    expect(stored.find((e) => e.id && e.title === 'Subject a')).toMatchObject({ subject: 'Subject a', location: 'Room 4' });
    expect(stored.find((e) => e.private)).toMatchObject({ subject: null, location: null, title: 'Busy' });
  });

  it('rejects unknown fields (attendees, body) and stores nothing', async () => {
    const { push, events } = await setup('strict');
    const res = await push(snap([{ ...ev('a', 8), attendees: ['person@example.test'] }]));
    expect(res.statusCode).toBe(400);
    expect(JSON.stringify(res.json())).not.toContain('person@example.test');
    expect((await push(snap([{ ...ev('a', 8), body: 'secret agenda' }]))).statusCode).toBe(400);
    expect(await events()).toHaveLength(0);
  });

  it('answers an invalid snapshot with INVALID_SNAPSHOT and content-free details.issues', async () => {
    const { push } = await setup('refusal');
    const marker = 'MARKER-Zq7-value';
    const res = await push(snap([{ ...ev('a', 8), attendees: [marker], availability: marker }]));
    expect(res.statusCode).toBe(400);
    const json = res.json<{ code: string; details?: { issues?: string[] } }>();
    expect(json.code).toBe('INVALID_SNAPSHOT');
    const issues = json.details?.issues;
    expect(Array.isArray(issues)).toBe(true);
    expect(issues!.length).toBeGreaterThan(0);
    expect(issues!.join('\n')).toMatch(/events\.0/);
    expect(JSON.stringify(res.json())).not.toContain(marker);
  });

  it('answers a malformed Idempotency-Key with INVALID_IDEMPOTENCY_KEY', async () => {
    const { push } = await setup('badkey');
    const res = await push(snap([ev('a', 8)]), { 'idempotency-key': 'short' });
    expect(res.statusCode).toBe(400);
    expect(res.json<{ code: string }>().code).toBe('INVALID_IDEMPOTENCY_KEY');
  });

  it('updates changed events, deletes missing ones only on a complete snapshot inside the window', async () => {
    const { push, events } = await setup('reconcile');
    await push(snap([ev('keep', 8), ev('change', 9), ev('gone', 10)]));
    // Out of this smaller window: must survive even though it is missing.
    await push(snap([ev('later', 20)], true, { start: '2026-12-15T00:00:00Z', end: '2027-01-01T00:00:00Z' }));

    const incomplete = body<SnapshotRunDto>(await push(snap([ev('keep', 8)], false, { start: '2026-12-01T00:00:00Z', end: '2026-12-15T00:00:00Z' })));
    expect(incomplete).toMatchObject({ deleted: 0, unchanged: 1 });
    expect((await events()).map((e) => e.start).length).toBe(4);

    const complete = body<SnapshotRunDto>(
      await push(snap([ev('keep', 8), ev('change', 9, { availability: 'tentative' })], true, { start: '2026-12-01T00:00:00Z', end: '2026-12-15T00:00:00Z' })),
    );
    expect(complete).toMatchObject({ added: 0, updated: 1, deleted: 1, unchanged: 1 });
    const left = await events();
    expect(left).toHaveLength(3);
    expect(left.find((e) => e.availability === 'tentative')).toBeDefined();
  });

  it('revives a deleted event that comes back', async () => {
    const { push, events } = await setup('revive');
    await push(snap([ev('x', 8)]));
    await push(snap([]));
    expect(await events()).toHaveLength(0);
    expect(body<SnapshotRunDto>(await push(snap([ev('x', 8)])))).toMatchObject({ added: 1 });
    expect(await events()).toHaveLength(1);
  });

  it('is idempotent: a replayed Idempotency-Key returns the first result and changes nothing', async () => {
    const { push, events, source, token } = await setup('idem');
    const key = { 'idempotency-key': `run-${run}-0001` };
    const first = body<SnapshotRunDto>(await push(snap([ev('a', 8)]), key));
    const again = body<SnapshotRunDto>(await push(snap([ev('a', 8), ev('b', 9)]), key));
    expect(again).toMatchObject({ id: first.id, status: 'replayed', added: 1 });
    expect(await events()).toHaveLength(1);
    const history = body<SnapshotRunDto[]>(await app.inject({ method: 'GET', url: `/api/sources/${source.id}/snapshots`, headers: as(token) }));
    expect(history).toHaveLength(1);
  });

  it('keeps all-day events, time zones and recurrence instances distinct', async () => {
    const { push, events } = await setup('shapes');
    await push(
      snap([
        { id: 'allday', start: '2026-12-24', end: '2026-12-26', allDay: true, availability: 'out_of_office' },
        { id: 'series:2026-12-07', start: '2026-12-07T08:00:00-06:00', end: '2026-12-07T08:30:00-06:00', timeZone: 'America/Costa_Rica', recurring: true },
        { id: 'series:2026-12-14', start: '2026-12-14T08:00:00-06:00', end: '2026-12-14T08:30:00-06:00', timeZone: 'America/Costa_Rica', recurring: true },
      ]),
    );
    const stored = await events();
    expect(stored.find((e) => e.allDay)).toMatchObject({ start: '2026-12-24', end: '2026-12-26', availability: 'out_of_office' });
    expect(stored.filter((e) => e.recurring)).toHaveLength(2);
    expect(stored.find((e) => e.recurring)).toMatchObject({ timeZone: 'America/Costa_Rica', start: '2026-12-07T08:00:00-06:00' });
  });

  it('reports free/busy, status and refuses another user', async () => {
    const { push, token, source } = await setup('freebusy');
    await push(snap([ev('a', 8), ev('b', 8, { start: '2026-12-08T15:30:00Z', end: '2026-12-08T17:00:00Z' }), ev('f', 8, { availability: 'free', start: '2026-12-08T18:00:00Z', end: '2026-12-08T19:00:00Z' })]));
    const fb = body<FreeBusyDto>(
      await app.inject({ method: 'GET', url: '/api/events/free-busy?from=2026-12-08T14:00:00Z&to=2026-12-08T20:00:00Z', headers: as(token) }),
    );
    expect(fb.busy).toEqual([{ start: '2026-12-08T15:00:00.000Z', end: '2026-12-08T17:00:00.000Z', availability: 'busy' }]);
    expect(fb.free.map((f) => f.minutes)).toEqual([60, 180]);

    const status = body<StatusDto>(await app.inject({ method: 'GET', url: '/api/status', headers: as(token) }));
    expect(status.sources.find((s) => s.id === source.id)).toMatchObject({ eventCount: 3, stale: false });
    expect(status.google).toMatchObject({ connected: false, status: 'disconnected' });

    const other = await login(app, `intruder-${run}@example.test`, 'contributor');
    expect((await app.inject({ method: 'POST', url: `/api/sources/${source.id}/snapshots`, headers: as(other), payload: snap([]) })).statusCode).toBe(404);
  });
});
