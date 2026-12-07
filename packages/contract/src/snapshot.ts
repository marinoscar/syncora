import { z } from 'zod';

/**
 * The calendar snapshot contract (VISION §4, §6, §7).
 *
 * A connector (the Windows PowerShell connector, or `syncora snapshot push`)
 * sends one snapshot per run: every event of one source inside a bounded
 * window, already filtered by the source's field policy. The schema is
 * STRICT: an unknown field (attendees, organizer, body, attachments,
 * conferencing data, ...) rejects the whole snapshot instead of being
 * silently stored. That is the server's half of the privacy boundary.
 */

/** The current snapshot schema version. A connector sends it as `version`. */
export const SNAPSHOT_VERSION = 1 as const;

/** The most events one snapshot may carry (a snapshot must stay under the 2 MiB request limit). */
export const MAX_SNAPSHOT_EVENTS = 3000;

/** The longest window a snapshot may cover, in days. */
export const MAX_WINDOW_DAYS = 400;

/** Normalized availability. Outlook's values map onto these; Google gets a safe fallback. */
export const AVAILABILITY = ['free', 'busy', 'tentative', 'out_of_office', 'working_elsewhere', 'unknown'] as const;
export type Availability = (typeof AVAILABILITY)[number];

const DATE_ONLY = /^\d{4}-\d{2}-\d{2}$/;
/** An ISO 8601 date-time WITH an explicit offset (`Z` or `+hh:mm`): never a floating local time. */
const DATE_TIME = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d{1,9})?)?(Z|[+-]\d{2}:\d{2})$/;

/** An IANA zone name such as `America/Costa_Rica`, or `UTC`. Content-free by construction. */
const timeZoneSchema = z
  .string()
  .min(1)
  .max(64)
  .regex(/^[A-Za-z_]+(\/[A-Za-z0-9_+-]+){0,3}$|^UTC$/, 'Must be an IANA time zone name');

/** An opaque identifier chosen by the connector (a hash, never an address). */
export const opaqueIdSchema = z
  .string()
  .min(1)
  .max(256)
  .regex(/^[A-Za-z0-9._:\-=+/]+$/, 'Must be an opaque identifier (no spaces)');

/** One event in a snapshot. */
export const snapshotEventSchema = z
  .strictObject({
    /** Stable opaque id; a recurring meeting's instances each carry their own (series id + instance start). */
    id: opaqueIdSchema,
    /** `YYYY-MM-DD` when `allDay`, otherwise an ISO date-time with offset. */
    start: z.string().max(40),
    /** Exclusive end: `YYYY-MM-DD` (the day after the last day) when `allDay`, otherwise an ISO date-time with offset. */
    end: z.string().max(40),
    allDay: z.boolean().default(false),
    /** The event's own time zone, when the source knows it. */
    timeZone: timeZoneSchema.nullish(),
    /** Present only when the source's policy allows subjects. */
    subject: z.string().max(500).nullish(),
    /** Present only when the source's policy allows locations. */
    location: z.string().max(500).nullish(),
    availability: z.enum(AVAILABILITY).default('busy'),
    /** Marked private / sensitive at the source. Private events are availability-only by default. */
    private: z.boolean().default(false),
    /** An instance of a recurring series. Informational. */
    recurring: z.boolean().default(false),
  })
  .superRefine((event, ctx) => {
    const pattern = event.allDay ? DATE_ONLY : DATE_TIME;
    const what = event.allDay ? 'YYYY-MM-DD for an all-day event' : 'an ISO date-time with offset';
    if (!pattern.test(event.start)) ctx.addIssue({ code: 'custom', path: ['start'], message: `start must be ${what}` });
    if (!pattern.test(event.end)) ctx.addIssue({ code: 'custom', path: ['end'], message: `end must be ${what}` });
    if (pattern.test(event.start) && pattern.test(event.end) && instantOf(event.end, event.allDay) < instantOf(event.start, event.allDay)) {
      ctx.addIssue({ code: 'custom', path: ['end'], message: 'end must not be before start' });
    }
  });
export type SnapshotEventInput = z.input<typeof snapshotEventSchema>;
export type SnapshotEvent = z.output<typeof snapshotEventSchema>;

/** The whole snapshot: `POST /api/sources/:id/snapshots`. */
export const snapshotSchema = z
  .strictObject({
    version: z.literal(SNAPSHOT_VERSION),
    /** The scanned window, `[start, end)`, ISO date-times with offset. */
    window: z.strictObject({
      start: z.string().regex(DATE_TIME, 'window.start must be an ISO date-time with offset'),
      end: z.string().regex(DATE_TIME, 'window.end must be an ISO date-time with offset'),
    }),
    /**
     * `true` only when the connector read EVERY event of the source inside the
     * window without error. Only a complete snapshot may delete events.
     */
    complete: z.boolean(),
    /** When the connector produced the snapshot. */
    generatedAt: z.string().regex(DATE_TIME).optional(),
    /** The connector's name and version, for diagnostics. */
    client: z
      .strictObject({
        name: z.string().min(1).max(64).regex(/^[A-Za-z0-9._ -]+$/),
        version: z.string().min(1).max(32).regex(/^[A-Za-z0-9._+-]+$/),
      })
      .optional(),
    events: z.array(snapshotEventSchema).max(MAX_SNAPSHOT_EVENTS),
  })
  .superRefine((snapshot, ctx) => {
    const start = Date.parse(snapshot.window.start);
    const end = Date.parse(snapshot.window.end);
    if (!(end > start)) ctx.addIssue({ code: 'custom', path: ['window', 'end'], message: 'window.end must be after window.start' });
    else if (end - start > MAX_WINDOW_DAYS * 86_400_000) {
      ctx.addIssue({ code: 'custom', path: ['window'], message: `window must not exceed ${MAX_WINDOW_DAYS} days` });
    }
    const seen = new Set<string>();
    snapshot.events.forEach((event, i) => {
      if (seen.has(event.id)) ctx.addIssue({ code: 'custom', path: ['events', i, 'id'], message: 'duplicate event id' });
      seen.add(event.id);
    });
  });
export type SnapshotInput = z.input<typeof snapshotSchema>;
export type Snapshot = z.output<typeof snapshotSchema>;

/**
 * The instant an event boundary stands for. An all-day date is read as UTC
 * midnight: good enough to place it in a window, never shown to anyone.
 */
export function instantOf(value: string, allDay: boolean): number {
  return allDay ? Date.parse(`${value}T00:00:00Z`) : Date.parse(value);
}

/** Validation issues as `path: message` lines, content-free (no field values). */
export function describeIssues(error: z.ZodError): string[] {
  return error.issues.slice(0, 20).map((issue) => `${issue.path.join('.') || '(root)'}: ${issue.message}`);
}
