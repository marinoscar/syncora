// The db tier: Google connection and the push to Google Calendar (VISION §5),
// against an in-memory Google (test/helpers/fake-google.ts).
import type { NestFastifyApplication } from '@nestjs/platform-fastify';
import type { GoogleConnectionDto, SourceDto } from '@syncora/contract';

import { GoogleService } from '../src/calendar/google/google.service';
import { CalendarPushHandler } from '../src/calendar/sync/push.job';
import { CalendarPushScheduleHandler } from '../src/calendar/sync/push-schedule.task';
import { CalendarRemoveSyncedHandler } from '../src/calendar/sync/remove-synced.job';
import { PrismaService } from '../src/prisma/prisma.service';
import { FakeGoogle } from './helpers/fake-google';
import { as, body, bootApp, login } from './helpers/http-app';

let app: NestFastifyApplication;
let google: FakeGoogle;
const run = `${Date.now()}`;
const WINDOW = { start: '2026-12-01T00:00:00Z', end: '2027-01-01T00:00:00Z' };
const ev = (id: string, day: number, extra: Record<string, unknown> = {}) => ({
  id,
  start: `2026-12-${String(day).padStart(2, '0')}T15:00:00Z`,
  end: `2026-12-${String(day).padStart(2, '0')}T16:00:00Z`,
  subject: `Subject ${id}`,
  availability: 'busy',
  ...extra,
});
const snap = (events: unknown[], complete = true) => ({ version: 1, window: WINDOW, complete, events });

async function connected(name: string, policy: Record<string, unknown> = {}) {
  const token = await login(app, `${name}-${run}@example.test`, 'contributor');
  const start = await app.inject({ method: 'POST', url: '/api/google/connect', headers: as(token) });
  expect(start.statusCode).toBe(200);
  const url = new URL(body<{ url: string }>(start).url);
  expect(url.searchParams.get('scope')).toContain('calendar.app.created');
  expect(url.searchParams.get('access_type')).toBe('offline');
  const back = await app.inject({ method: 'GET', url: `/api/google/oauth/callback?code=good-code&state=${encodeURIComponent(url.searchParams.get('state')!)}` });
  expect(back.statusCode).toBe(302);
  expect(String(back.headers.location)).toContain('/google?status=connected');
  const source = body<SourceDto>(await app.inject({ method: 'POST', url: '/api/sources', headers: as(token), payload: { name, ...policy } }));
  const userId = (await app.get(PrismaService).calendarSource.findUniqueOrThrow({ where: { id: source.id } })).userId;
  const push = (payload: unknown) => app.inject({ method: 'POST', url: `/api/sources/${source.id}/snapshots`, headers: as(token), payload: payload as object });
  const runPush = () => app.get(CalendarPushHandler).push({ userId, sourceId: source.id, trigger: 'manual' });
  return { token, source, userId, push, runPush };
}

beforeAll(async () => {
  process.env.GOOGLE_CLIENT_ID ??= 'ci-google-client-id';
  process.env.GOOGLE_CLIENT_SECRET ??= 'ci-google-client-secret';
  // The test drives every push itself; the background worker would race it for the source's lease.
  process.env.JOBS_WORKER_MODE = 'off';
  app = await bootApp();
});

beforeEach(() => {
  google = new FakeGoogle();
  google.seedForeign();
  app.get(GoogleService).useFetch(google.fetch);
});

afterAll(async () => {
  await app?.close();
});

describe('Google connection', () => {
  it('rejects a forged or tampered state and never stores anything', async () => {
    const token = await login(app, `forger-${run}@example.test`, 'contributor');
    const bad = await app.inject({ method: 'GET', url: '/api/google/oauth/callback?code=good-code&state=abc.def' });
    expect(String(bad.headers.location)).toContain('status=invalid_state');
    const status = body<GoogleConnectionDto>(await app.inject({ method: 'GET', url: '/api/google', headers: as(token) }));
    expect(status).toMatchObject({ connected: false, configured: true });
  });

  it('connects, shows the account and never returns a token', async () => {
    const { token } = await connected('conn');
    const res = await app.inject({ method: 'GET', url: '/api/google', headers: as(token) });
    expect(body<GoogleConnectionDto>(res)).toMatchObject({ connected: true, status: 'connected', accountEmail: 'owner@example.test' });
    expect(res.body).not.toContain('refresh-token-1');
    expect(res.body).not.toContain('access-');
  });

  it('disconnects: revokes at Google and stops pushes', async () => {
    const { token, push, runPush } = await connected('disc');
    expect((await app.inject({ method: 'POST', url: '/api/google/disconnect', headers: as(token) })).statusCode).toBe(204);
    expect(google.revoked).toBe(true);
    await push(snap([ev('a', 8)]));
    expect((await runPush()).status).toBe('skipped');
  });
});

describe('push to Google', () => {
  it('creates the Syncora calendar and events with the policy applied, no attendees or reminders', async () => {
    const { push, runPush, source, token } = await connected('create');
    const snapshot = await push(snap([ev('a', 8), ev('b', 9, { availability: 'free' }), { id: 'd', start: '2026-12-24', end: '2026-12-25', allDay: true, availability: 'out_of_office' }]));
    expect(snapshot.statusCode).toBe(201);
    expect((await runPush())).toMatchObject({ status: 'succeeded', created: 3, updated: 0, deleted: 0, failed: 0 });

    const calendars = [...google.calendars.values()].filter((c) => c.id !== 'primary');
    expect(calendars).toHaveLength(1);
    expect(calendars[0]!.summary).toBe('Syncora — create');
    const events = google.syncoraEvents();
    expect(events).toHaveLength(3);
    for (const e of events) {
      expect(e).toMatchObject({ summary: 'Busy', reminders: { useDefault: false, overrides: [] }, extendedProperties: { private: { syncora: '1' } } });
      expect(e).not.toHaveProperty('attendees');
      expect(e).not.toHaveProperty('description');
    }
    expect(events.find((e) => (e.start as { date?: string }).date === '2026-12-24')).toMatchObject({ end: { date: '2026-12-25' }, colorId: '11' });
    expect(events.filter((e) => e.transparency === 'transparent')).toHaveLength(1);

    const after = body<SourceDto>(await app.inject({ method: 'GET', url: `/api/sources/${source.id}`, headers: as(token) }));
    expect(after).toMatchObject({ destinationCalendarName: 'Syncora — create', lastPushStatus: 'succeeded' });
    // The owner's own calendar was never touched.
    expect(google.calls.some((c) => c.path.includes('/calendars/primary'))).toBe(false);
    expect(google.calendars.get('primary')!.events.get('mine')!.body).toEqual({ summary: 'Dentist' });
  });

  it('updates changed events and deletes removed ones, without duplicates', async () => {
    const { push, runPush } = await connected('update', { subjectMode: 'actual' });
    await push(snap([ev('a', 8), ev('b', 9)]));
    await runPush();
    await push(snap([ev('a', 8, { subject: 'Renamed' })]));
    expect(await runPush()).toMatchObject({ status: 'succeeded', created: 0, updated: 1, deleted: 1 });
    const events = google.syncoraEvents();
    expect(events).toHaveLength(1);
    expect(events[0]).toMatchObject({ summary: 'Renamed' });
    // Nothing pending: a second push changes nothing.
    expect(await runPush()).toMatchObject({ created: 0, updated: 0, deleted: 0 });
  });

  it('never duplicates after a crash between insert and bookkeeping (deterministic ids)', async () => {
    const { push, runPush, source } = await connected('crash');
    await push(snap([ev('a', 8)]));
    await runPush();
    // Forget the mapping, as if the process died right after Google created the event.
    await app.get(PrismaService).calendarEvent.updateMany({ where: { sourceId: source.id }, data: { googleEventId: null, pushState: 'pending' } });
    expect(await runPush()).toMatchObject({ status: 'succeeded', created: 0, updated: 1 });
    expect(google.syncoraEvents()).toHaveLength(1);
  });

  it('recreates the calendar when the owner deleted it in Google', async () => {
    const { push, runPush } = await connected('recreate');
    await push(snap([ev('a', 8)]));
    await runPush();
    for (const id of [...google.calendars.keys()]) if (id !== 'primary') google.calendars.delete(id);
    await push(snap([ev('a', 8), ev('b', 9)]));
    expect(await runPush()).toMatchObject({ status: 'succeeded', created: 2 });
    expect(google.syncoraEvents()).toHaveLength(2);
  });

  it('stops as partial on a rate limit, leaves events pending, and finishes on retry', async () => {
    const { push, runPush, source } = await connected('ratelimit');
    await push(snap([ev('a', 8)]));
    await runPush(); // creates the calendar
    await push(snap([ev('a', 8), ev('b', 9)]));
    google.failNext = { status: 429, count: 10 };
    expect(await runPush()).toMatchObject({ status: 'partial' });
    expect(await app.get(PrismaService).calendarEvent.count({ where: { sourceId: source.id, pushState: 'pending' } })).toBe(1);
    google.failNext = null;
    expect(await runPush()).toMatchObject({ status: 'succeeded', created: 1 });
  });

  it('marks the connection revoked when Google refuses the grant', async () => {
    const { push, runPush, token } = await connected('revoked');
    await push(snap([ev('a', 8)]));
    google.revoked = true;
    expect(await runPush()).toMatchObject({ status: 'failed', errorCode: 'GOOGLE_AUTH' });
    expect(body<GoogleConnectionDto>(await app.inject({ method: 'GET', url: '/api/google', headers: as(token) }))).toMatchObject({ status: 'revoked', connected: false });
  });

  it('lets only one push of a source run at a time', async () => {
    const { push, runPush, source } = await connected('lease');
    await push(snap([ev('a', 8)]));
    const [first, second] = await Promise.all([runPush(), runPush()]);
    const outcomes = [first, second].map((o) => o.errorCode);
    expect(outcomes).toContain('PUSH_BUSY');
    expect(google.calendars.size - 1).toBe(1);
    expect(google.syncoraEvents()).toHaveLength(1);
    const after = await app.get(PrismaService).calendarSource.findUniqueOrThrow({ where: { id: source.id } });
    expect(after.pushLockedUntil).toBeNull();
  });

  it('schedules due sources, and remove-synced deletes the calendar and pauses the source', async () => {
    const { push, runPush, source, userId, token } = await connected('remove');
    await push(snap([ev('a', 8)]));
    const due = await app.get(CalendarPushScheduleHandler).dueSources(new Date());
    expect(due.map((d) => d.id)).toContain(source.id);
    await runPush();
    expect(google.syncoraEvents()).toHaveLength(1);

    const queued = await app.inject({ method: 'POST', url: `/api/sources/${source.id}/sync`, headers: as(token) });
    expect(body<{ queued: boolean }>(queued).queued).toBe(true);

    await app.get(CalendarRemoveSyncedHandler).remove({ userId, sourceId: source.id, deleteSource: false });
    expect(google.syncoraEvents()).toHaveLength(0);
    expect(google.calendars.has('primary')).toBe(true);
    const after = body<SourceDto>(await app.inject({ method: 'GET', url: `/api/sources/${source.id}`, headers: as(token) }));
    expect(after).toMatchObject({ status: 'paused', destinationCalendarId: null });
  });
});
