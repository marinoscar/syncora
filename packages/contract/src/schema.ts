import { z } from 'zod';

import { snapshotSchema } from './snapshot.js';

/**
 * The published snapshot contract as a JSON Schema (draft 2020-12), for
 * connectors that cannot import zod (the PowerShell connector). Generated from
 * {@link snapshotSchema} with `io: 'input'`, so a field with a default is
 * optional, and every object stays `additionalProperties: false`.
 *
 * Not expressible in JSON Schema, still enforced by the server: an event's
 * `start`/`end` must be `YYYY-MM-DD` when `allDay` and an ISO date-time with an
 * offset otherwise, `end` must not precede `start`, event ids are unique,
 * `window.end` must be after `window.start` and the window at most
 * `MAX_WINDOW_DAYS` days.
 */
export function buildSnapshotJsonSchema(): Record<string, unknown> {
  const schema = z.toJSONSchema(snapshotSchema, { io: 'input', target: 'draft-2020-12', unrepresentable: 'any' }) as Record<string, unknown>;
  return {
    ...schema,
    $id: 'https://syncora.invalid/schema/snapshot.schema.json',
    title: 'Syncora calendar snapshot',
    description: 'POST /api/sources/{id}/snapshots body. Unknown fields are rejected. See docs/connector-api.md.',
  };
}
