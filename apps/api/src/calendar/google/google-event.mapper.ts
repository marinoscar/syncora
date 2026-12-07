import { createHash } from 'node:crypto';

import type { Availability } from '@syncora/contract';

import type { GoogleEventBody } from './google-calendar.client';

/** The stored event fields the mapper reads. */
export interface MappableEvent {
  sourceId: string;
  externalId: string;
  start: string;
  end: string;
  allDay: boolean;
  timeZone: string | null;
  subject: string | null;
  location: string | null;
  availability: string;
  isPrivate: boolean;
}

const BASE32HEX = '0123456789abcdefghijklmnopqrstuv';

/**
 * A deterministic Google event id for one source event: base32hex of
 * SHA-256(sourceId, externalId), 52 characters (Google allows a-v and 0-9,
 * 5-1024 long). The same event always gets the same id, so an insert retried
 * after a crash answers 409 instead of creating a duplicate. The opaque source
 * id is never sent to Google.
 */
export function googleEventIdFor(sourceId: string, externalId: string): string {
  const digest = createHash('sha256').update(`${sourceId}\u0000${externalId}`).digest();
  let bits = 0;
  let value = 0;
  let out = '';
  for (const byte of digest) {
    value = (value << 8) | byte;
    bits += 8;
    while (bits >= 5) {
      out += BASE32HEX[(value >>> (bits - 5)) & 31];
      bits -= 5;
    }
  }
  if (bits > 0) out += BASE32HEX[(value << (5 - bits)) & 31];
  return out;
}

/**
 * Outlook availability → Google (VISION §4: exact parity is not assumed).
 * Google has only busy (`opaque`) and free (`transparent`); the finer
 * distinctions are kept visible with a colour.
 */
export const AVAILABILITY_MAPPING: Record<Availability, { transparency: 'opaque' | 'transparent'; colorId?: string }> = {
  busy: { transparency: 'opaque' },
  out_of_office: { transparency: 'opaque', colorId: '11' },
  working_elsewhere: { transparency: 'opaque', colorId: '2' },
  tentative: { transparency: 'opaque', colorId: '5' },
  unknown: { transparency: 'opaque' },
  free: { transparency: 'transparent', colorId: '8' },
};

/** The marker that identifies a Syncora-managed event (and only that). */
export const SYNCORA_MARKER = 'syncora';

/** The Google event body for one stored event. No attendees, no reminders, no invitations. */
export function toGoogleEvent(event: MappableEvent, genericTitle: string): GoogleEventBody {
  const mapping = AVAILABILITY_MAPPING[(event.availability as Availability) in AVAILABILITY_MAPPING ? (event.availability as Availability) : 'unknown'];
  const boundary = (value: string) => (event.allDay ? { date: value } : { dateTime: value, ...(event.timeZone ? { timeZone: event.timeZone } : {}) });
  return {
    id: googleEventIdFor(event.sourceId, event.externalId),
    summary: event.subject ?? genericTitle,
    ...(event.location ? { location: event.location } : {}),
    start: boundary(event.start),
    end: boundary(event.end),
    transparency: mapping.transparency,
    visibility: event.isPrivate ? 'private' : 'default',
    ...(mapping.colorId ? { colorId: mapping.colorId } : {}),
    reminders: { useDefault: false, overrides: [] },
    extendedProperties: { private: { [SYNCORA_MARKER]: '1' } },
  };
}
