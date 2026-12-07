import { describe, expect, it } from 'vitest';

import {
  applyFieldPolicy,
  canonicalEvent,
  DEFAULT_FIELD_POLICY,
  planReconcile,
  sanitizeLocation,
  snapshotSchema,
  type FieldPolicy,
  type IncomingEvent,
} from './index.js';

const base = {
  version: 1,
  window: { start: '2026-12-01T00:00:00Z', end: '2026-12-31T00:00:00Z' },
  complete: true,
  events: [
    { id: 'a1', start: '2026-12-08T09:00:00-06:00', end: '2026-12-08T10:00:00-06:00', subject: 'Board review', availability: 'busy' },
    { id: 'a2', start: '2026-12-09', end: '2026-12-10', allDay: true, availability: 'out_of_office' },
  ],
};

describe('snapshotSchema', () => {
  it('accepts a minimal valid snapshot and fills defaults', () => {
    const parsed = snapshotSchema.parse(base);
    expect(parsed.events[0]).toMatchObject({ allDay: false, private: false, recurring: false });
  });

  it.each(['attendees', 'organizer', 'body', 'attachments'])('rejects an event carrying %s', (field) => {
    const bad = { ...base, events: [{ ...base.events[0], [field]: ['person@example.test'] }] };
    expect(snapshotSchema.safeParse(bad).success).toBe(false);
  });

  it('rejects an unknown top-level field', () => {
    expect(snapshotSchema.safeParse({ ...base, mailbox: 'x' }).success).toBe(false);
  });

  it('rejects floating local times and inverted ranges', () => {
    const floating = { ...base, events: [{ id: 'x', start: '2026-12-08T09:00:00', end: '2026-12-08T10:00:00' }] };
    expect(snapshotSchema.safeParse(floating).success).toBe(false);
    const inverted = { ...base, events: [{ id: 'x', start: '2026-12-08T10:00:00Z', end: '2026-12-08T09:00:00Z' }] };
    expect(snapshotSchema.safeParse(inverted).success).toBe(false);
  });

  it('rejects all-day events given as date-times', () => {
    const bad = { ...base, events: [{ id: 'x', start: '2026-12-08T00:00:00Z', end: '2026-12-09T00:00:00Z', allDay: true }] };
    expect(snapshotSchema.safeParse(bad).success).toBe(false);
  });

  it('rejects duplicate ids and oversized windows', () => {
    expect(snapshotSchema.safeParse({ ...base, events: [base.events[0], base.events[0]] }).success).toBe(false);
    expect(snapshotSchema.safeParse({ ...base, window: { start: '2025-01-01T00:00:00Z', end: '2026-12-31T00:00:00Z' } }).success).toBe(false);
  });

  it('distinguishes recurrence instances by id', () => {
    const parsed = snapshotSchema.parse({
      ...base,
      events: [
        { id: 'series1:2026-12-08', start: '2026-12-08T09:00:00Z', end: '2026-12-08T09:30:00Z', recurring: true },
        { id: 'series1:2026-12-15', start: '2026-12-15T09:00:00Z', end: '2026-12-15T09:30:00Z', recurring: true },
      ],
    });
    expect(parsed.events).toHaveLength(2);
  });
});

describe('applyFieldPolicy', () => {
  const event = snapshotSchema.parse({
    ...base,
    events: [{ id: 'e', start: '2026-12-08T09:00:00Z', end: '2026-12-08T10:00:00Z', subject: 'Sync with a@b.test', location: 'Room 4 https://teams.example/join/123 +1 (555) 010-9999' }],
  }).events[0]!;

  it('withholds subject and location by default', () => {
    const out = applyFieldPolicy(event, DEFAULT_FIELD_POLICY);
    expect(out.subject).toBeNull();
    expect(out.location).toBeNull();
  });

  it('keeps an opted-in subject and a cleaned location', () => {
    const policy: FieldPolicy = { ...DEFAULT_FIELD_POLICY, subjectMode: 'actual', locationMode: 'actual' };
    const out = applyFieldPolicy(event, policy);
    expect(out.subject).toBe('Sync with');
    expect(out.location).toBe('Room 4');
  });

  it('makes private events availability-only by default', () => {
    const policy: FieldPolicy = { ...DEFAULT_FIELD_POLICY, subjectMode: 'actual', locationMode: 'actual' };
    const out = applyFieldPolicy({ ...event, private: true }, policy);
    expect(out.subject).toBeNull();
    expect(out.location).toBeNull();
    expect(out.availability).toBe('busy');
  });

  it('preserves times, all-day and time zone', () => {
    const allDay = snapshotSchema.parse(base).events[1]!;
    const out = applyFieldPolicy({ ...allDay, timeZone: 'America/Costa_Rica' }, DEFAULT_FIELD_POLICY);
    expect(out).toMatchObject({ start: '2026-12-09', end: '2026-12-10', allDay: true, timeZone: 'America/Costa_Rica' });
  });
});

describe('sanitizeLocation', () => {
  it('drops meeting links, emails and phone numbers', () => {
    expect(sanitizeLocation('Microsoft Teams Meeting')).toBeNull();
    expect(sanitizeLocation('https://zoom.us/j/123456789?pwd=abc')).toBeNull();
    expect(sanitizeLocation('Office, Floor 3; host@example.test')).toBe('Office Floor 3');
  });
});

describe('planReconcile', () => {
  const window = { start: '2026-12-01T00:00:00Z', end: '2026-12-31T00:00:00Z' };
  const inc = (id: string, fp: string): IncomingEvent => ({
    fingerprint: fp,
    event: { id, start: '2026-12-08T09:00:00Z', end: '2026-12-08T10:00:00Z', allDay: false, timeZone: null, subject: null, location: null, availability: 'busy', private: false, recurring: false },
  });
  const stored = [
    { externalId: 'keep', fingerprint: 'f1', startAt: Date.parse('2026-12-05T00:00:00Z') },
    { externalId: 'change', fingerprint: 'f2', startAt: Date.parse('2026-12-06T00:00:00Z') },
    { externalId: 'gone', fingerprint: 'f3', startAt: Date.parse('2026-12-07T00:00:00Z') },
    { externalId: 'outside', fingerprint: 'f4', startAt: Date.parse('2027-02-01T00:00:00Z') },
  ];

  it('adds, updates, keeps and deletes inside the window on a complete snapshot', () => {
    const plan = planReconcile({ stored, incoming: [inc('keep', 'f1'), inc('change', 'f2b'), inc('new', 'f5')], window, complete: true });
    expect(plan.add.map((i) => i.event.id)).toEqual(['new']);
    expect(plan.update.map((i) => i.event.id)).toEqual(['change']);
    expect(plan.unchanged).toEqual(['keep']);
    expect(plan.delete).toEqual(['gone']);
  });

  it('never deletes on an incomplete snapshot', () => {
    const plan = planReconcile({ stored, incoming: [], window, complete: false });
    expect(plan.delete).toEqual([]);
  });

  it('is idempotent: a replay changes nothing', () => {
    const plan = planReconcile({ stored: [{ externalId: 'keep', fingerprint: 'f1', startAt: 0 }], incoming: [inc('keep', 'f1')], window, complete: true });
    expect(plan).toEqual({ add: [], update: [], unchanged: ['keep'], delete: [] });
  });

  it('canonical text changes with any managed field', () => {
    const a = inc('x', '').event;
    expect(canonicalEvent(a)).not.toBe(canonicalEvent({ ...a, availability: 'free' }));
  });
});
