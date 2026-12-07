import { z } from 'zod';

import type { Availability, SnapshotEvent } from './snapshot.js';

/**
 * A source's field policy (VISION §4, "Calendar data contract"). The
 * connector applies it before sending; the server applies it AGAIN before
 * storing, so a misconfigured or outdated connector still cannot put an
 * excluded field into Syncora.
 */
export const SUBJECT_MODES = ['generic', 'actual'] as const;
export const LOCATION_MODES = ['omit', 'actual'] as const;
export const PRIVATE_MODES = ['availability_only', 'apply_policy'] as const;

export const fieldPolicySchema = z.strictObject({
  /** `generic`: every event gets `genericTitle`; `actual`: the source subject (opt-in). */
  subjectMode: z.enum(SUBJECT_MODES),
  /** The title used when the subject is not synchronized. */
  genericTitle: z.string().trim().min(1).max(100),
  /** `omit` (default) or `actual` (opt-in; links, addresses and phone numbers are still stripped). */
  locationMode: z.enum(LOCATION_MODES),
  /** Private events: `availability_only` (default) or the same policy as other events. */
  privateMode: z.enum(PRIVATE_MODES),
});
export type FieldPolicy = z.infer<typeof fieldPolicySchema>;

/** The defaults: the most private representation. */
export const DEFAULT_FIELD_POLICY: FieldPolicy = {
  subjectMode: 'generic',
  genericTitle: 'Busy',
  locationMode: 'omit',
  privateMode: 'availability_only',
};

/** The managed fields Syncora stores for one event after the policy. */
export interface FilteredEvent {
  id: string;
  start: string;
  end: string;
  allDay: boolean;
  timeZone: string | null;
  /** `null` when the policy withholds the subject (the destination shows the generic title). */
  subject: string | null;
  location: string | null;
  availability: Availability;
  private: boolean;
  recurring: boolean;
}

const URL_PATTERN = /\b(?:https?|ftp|teams|zoommtg|msteams|sip|tel|mailto):\/?\/?[^\s;,]*/gi;
const WWW_PATTERN = /\bwww\.[^\s;,]+/gi;
const EMAIL_PATTERN = /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g;
/** A run of 7+ digits allowing spaces, dots, dashes and parentheses: phone numbers and meeting PINs. */
const PHONE_PATTERN = /\+?\(?\d[\d\s().-]{5,}\d/g;
const MEETING_WORDS = /\b(microsoft teams meeting|teams meeting|zoom meeting|google meet|webex|meeting id|passcode|pin)\b:?/gi;

/**
 * A location with meeting links, e-mail addresses, phone numbers and meeting
 * codes removed (VISION §4: "Location filtering should avoid copying meeting
 * links or contact details"). Returns `null` when nothing useful is left.
 */
export function sanitizeLocation(location: string | null | undefined): string | null {
  if (!location) return null;
  const cleaned = location
    .replace(URL_PATTERN, ' ')
    .replace(WWW_PATTERN, ' ')
    .replace(EMAIL_PATTERN, ' ')
    .replace(PHONE_PATTERN, ' ')
    .replace(MEETING_WORDS, ' ')
    .replace(/[\s;,]+/g, ' ')
    .replace(/^[\s\-:;,.]+|[\s\-:;,.]+$/g, '')
    .trim();
  return cleaned.length >= 2 ? cleaned.slice(0, 200) : null;
}

/** A subject trimmed and clipped; e-mail addresses removed. */
export function sanitizeSubject(subject: string | null | undefined): string | null {
  if (!subject) return null;
  const cleaned = subject.replace(EMAIL_PATTERN, ' ').replace(/\s+/g, ' ').trim();
  return cleaned.length > 0 ? cleaned.slice(0, 250) : null;
}

/** Applies a field policy to one validated event. Pure and deterministic. */
export function applyFieldPolicy(event: SnapshotEvent, policy: FieldPolicy): FilteredEvent {
  const availabilityOnly = event.private && policy.privateMode === 'availability_only';
  const subject = !availabilityOnly && policy.subjectMode === 'actual' ? sanitizeSubject(event.subject) : null;
  const location = !availabilityOnly && policy.locationMode === 'actual' ? sanitizeLocation(event.location) : null;
  return {
    id: event.id,
    start: event.start,
    end: event.end,
    allDay: event.allDay,
    timeZone: event.timeZone ?? null,
    subject,
    location,
    availability: event.availability,
    private: event.private,
    recurring: event.recurring,
  };
}

/** The title the destination shows for an event. */
export function displayTitle(event: Pick<FilteredEvent, 'subject'>, policy: Pick<FieldPolicy, 'genericTitle'>): string {
  return event.subject ?? policy.genericTitle;
}
