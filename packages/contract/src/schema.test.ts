import { readFileSync } from 'node:fs';
import { join } from 'node:path';

import Ajv2020 from 'ajv/dist/2020.js';
import { describe, expect, it } from 'vitest';

import { buildSnapshotJsonSchema } from './schema.js';

const committed = JSON.parse(readFileSync(join(__dirname, '..', 'schema', 'snapshot.schema.json'), 'utf8')) as object;

const valid = {
  version: 1,
  window: { start: '2026-12-01T00:00:00Z', end: '2026-12-31T00:00:00Z' },
  complete: true,
  client: { name: 'syncora-cli', version: '0.2.0' },
  events: [
    { id: 'evt-1', start: '2026-12-08T09:00:00-06:00', end: '2026-12-08T10:00:00-06:00', subject: 'Standup', availability: 'busy' },
    { id: 'evt-2', start: '2026-12-09', end: '2026-12-10', allDay: true, timeZone: null },
  ],
};

describe('snapshot.schema.json', () => {
  it('is not stale (run `npm run schema --workspace=@syncora/contract`)', () => {
    expect(committed).toEqual(JSON.parse(JSON.stringify(buildSnapshotJsonSchema())));
  });

  const validate = new Ajv2020({ strict: false }).compile(committed);

  it('accepts a valid snapshot', () => {
    expect(validate(valid)).toBe(true);
    expect(validate({ ...valid, events: [] })).toBe(true);
  });

  it.each(['attendees', 'body', 'organizer'])('rejects an event with a %s field', (field) => {
    const bad = { ...valid, events: [{ ...valid.events[0], [field]: field === 'attendees' ? ['person@example.test'] : 'x' }] };
    expect(validate(bad)).toBe(false);
  });

  it('rejects unknown top-level fields, a floating window and a wrong version', () => {
    expect(validate({ ...valid, mailbox: 'x' })).toBe(false);
    expect(validate({ ...valid, window: { start: '2026-12-01T00:00:00', end: '2026-12-31T00:00:00Z' } })).toBe(false);
    expect(validate({ ...valid, version: 2 })).toBe(false);
  });
});
