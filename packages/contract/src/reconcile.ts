import { instantOf } from './snapshot.js';
import type { FilteredEvent } from './policy.js';

/**
 * The canonical text a fingerprint is computed from: every managed field, in
 * a fixed order. Two events with the same canonical text need no update.
 */
export function canonicalEvent(event: FilteredEvent): string {
  return JSON.stringify([
    event.start,
    event.end,
    event.allDay,
    event.timeZone,
    event.subject,
    event.location,
    event.availability,
    event.private,
    event.recurring,
  ]);
}

/** What the server already holds for one live (not deleted) event of the source. */
export interface StoredEventState {
  externalId: string;
  fingerprint: string;
  /** The event's start instant (epoch ms). */
  startAt: number;
}

/** One incoming event with its fingerprint. */
export interface IncomingEvent {
  event: FilteredEvent;
  fingerprint: string;
}

export interface ReconcilePlan {
  add: IncomingEvent[];
  update: IncomingEvent[];
  unchanged: string[];
  /** External ids to mark deleted. Empty unless the snapshot is complete. */
  delete: string[];
}

export interface ReconcileInput {
  stored: readonly StoredEventState[];
  incoming: readonly IncomingEvent[];
  window: { start: string; end: string };
  complete: boolean;
}

/**
 * Plans how a snapshot changes the stored events (VISION §6).
 *
 * - New ids are added; known ids with a different fingerprint are updated.
 * - An event is deleted ONLY when the snapshot is complete AND the stored
 *   event starts inside the scanned window `[start, end)` AND the snapshot
 *   does not carry it. An incomplete snapshot never deletes; an event that
 *   left the window (it starts outside it) is kept.
 */
export function planReconcile(input: ReconcileInput): ReconcilePlan {
  const storedById = new Map(input.stored.map((s) => [s.externalId, s]));
  const plan: ReconcilePlan = { add: [], update: [], unchanged: [], delete: [] };
  const seen = new Set<string>();
  for (const item of input.incoming) {
    seen.add(item.event.id);
    const stored = storedById.get(item.event.id);
    if (!stored) plan.add.push(item);
    else if (stored.fingerprint !== item.fingerprint) plan.update.push(item);
    else plan.unchanged.push(item.event.id);
  }
  if (input.complete) {
    const start = Date.parse(input.window.start);
    const end = Date.parse(input.window.end);
    for (const stored of input.stored) {
      if (seen.has(stored.externalId)) continue;
      if (stored.startAt >= start && stored.startAt < end) plan.delete.push(stored.externalId);
    }
  }
  return plan;
}

/** The start instant of a filtered event (epoch ms). */
export function startInstant(event: Pick<FilteredEvent, 'start' | 'allDay'>): number {
  return instantOf(event.start, event.allDay);
}
