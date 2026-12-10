import { z } from 'zod';

import { LOCATION_MODES, PRIVATE_MODES, SUBJECT_MODES } from './policy.js';
import type { FieldPolicy } from './policy.js';
import type { Availability } from './snapshot.js';

/** The kinds of source Syncora accepts. One today. */
export const SOURCE_KINDS = ['outlook_desktop'] as const;
export type SourceKind = (typeof SOURCE_KINDS)[number];

export const SOURCE_STATUSES = ['active', 'paused'] as const;
export type SourceStatus = (typeof SOURCE_STATUSES)[number];

const sourceFields = {
  name: z.string().trim().min(1).max(100),
  subjectMode: z.enum(SUBJECT_MODES),
  genericTitle: z.string().trim().min(1).max(100),
  locationMode: z.enum(LOCATION_MODES),
  privateMode: z.enum(PRIVATE_MODES),
  /** Days before today the connector scans. */
  pastDays: z.number().int().min(0).max(90),
  /** Days after today the connector scans. */
  futureDays: z.number().int().min(1).max(365),
  /** Minutes between scheduled pushes to Google (the connector runs on its own schedule). */
  pushIntervalMinutes: z.number().int().min(15).max(1440),
  /** Hours without a snapshot before the source is shown as stale. */
  staleAfterHours: z.number().int().min(1).max(168),
};

/** `POST /api/sources`. Everything but the name has a private default. */
export const createSourceSchema = z.strictObject({
  name: sourceFields.name,
  kind: z.enum(SOURCE_KINDS).default('outlook_desktop'),
  subjectMode: sourceFields.subjectMode.optional(),
  genericTitle: sourceFields.genericTitle.optional(),
  locationMode: sourceFields.locationMode.optional(),
  privateMode: sourceFields.privateMode.optional(),
  pastDays: sourceFields.pastDays.optional(),
  futureDays: sourceFields.futureDays.optional(),
  pushIntervalMinutes: sourceFields.pushIntervalMinutes.optional(),
  staleAfterHours: sourceFields.staleAfterHours.optional(),
});
export type CreateSourceInput = z.input<typeof createSourceSchema>;

/** `PATCH /api/sources/:id`: at least one field. */
export const updateSourceSchema = z
  .strictObject({
    name: sourceFields.name.optional(),
    subjectMode: sourceFields.subjectMode.optional(),
    genericTitle: sourceFields.genericTitle.optional(),
    locationMode: sourceFields.locationMode.optional(),
    privateMode: sourceFields.privateMode.optional(),
    pastDays: sourceFields.pastDays.optional(),
    futureDays: sourceFields.futureDays.optional(),
    pushIntervalMinutes: sourceFields.pushIntervalMinutes.optional(),
    staleAfterHours: sourceFields.staleAfterHours.optional(),
    status: z.enum(SOURCE_STATUSES).optional(),
  })
  .refine((patch) => Object.keys(patch).length > 0, { message: 'Nothing to update' });
export type UpdateSourceInput = z.input<typeof updateSourceSchema>;

/** A source as the API returns it. */
export interface SourceDto {
  id: string;
  name: string;
  kind: SourceKind;
  status: SourceStatus;
  subjectMode: (typeof SUBJECT_MODES)[number];
  genericTitle: string;
  locationMode: (typeof LOCATION_MODES)[number];
  privateMode: (typeof PRIVATE_MODES)[number];
  pastDays: number;
  futureDays: number;
  pushIntervalMinutes: number;
  staleAfterHours: number;
  /** The Google calendar Syncora created for this source, once connected. */
  destinationCalendarId: string | null;
  destinationCalendarName: string | null;
  lastSnapshotAt: string | null;
  lastCompleteSnapshotAt: string | null;
  lastPushAt: string | null;
  lastPushStatus: PushStatus | null;
  eventCount: number;
  /** No snapshot for `staleAfterHours`: the connector may be offline. */
  stale: boolean;
  createdAt: string;
  updatedAt: string;
}

/** The window a connector should scan for a source, computed by the server. */
export interface SourceWindowDto {
  start: string;
  end: string;
}

export const SNAPSHOT_RUN_STATUSES = ['applied', 'replayed', 'rejected'] as const;
export type SnapshotRunStatus = (typeof SNAPSHOT_RUN_STATUSES)[number];

/** The result of `POST /api/sources/:id/snapshots`, and a row of the snapshot history. */
export interface SnapshotRunDto {
  id: string;
  sourceId: string;
  status: SnapshotRunStatus;
  complete: boolean;
  windowStart: string;
  windowEnd: string;
  received: number;
  added: number;
  updated: number;
  deleted: number;
  unchanged: number;
  clientName: string | null;
  clientVersion: string | null;
  errorCode: string | null;
  createdAt: string;
  /** The push job enqueued for this snapshot, when the source has a destination. */
  pushJobId?: string | null;
}

export const PUSH_STATUSES = ['running', 'succeeded', 'partial', 'failed'] as const;
export type PushStatus = (typeof PUSH_STATUSES)[number];

export const PUSH_TRIGGERS = ['snapshot', 'schedule', 'manual'] as const;
export type PushTrigger = (typeof PUSH_TRIGGERS)[number];

/** One push of a source to Google. */
export interface PushRunDto {
  id: string;
  sourceId: string;
  trigger: PushTrigger;
  status: PushStatus;
  created: number;
  updated: number;
  deleted: number;
  failed: number;
  errorCode: string | null;
  startedAt: string;
  finishedAt: string | null;
}

/** An event as Syncora holds it (already filtered by the source's policy). */
export interface EventDto {
  id: string;
  sourceId: string;
  start: string;
  end: string;
  allDay: boolean;
  timeZone: string | null;
  /** The title shown in the destination: the subject when synchronized, else the generic title. */
  title: string;
  subject: string | null;
  location: string | null;
  availability: Availability;
  private: boolean;
  recurring: boolean;
  pushState: PushState;
}

export const PUSH_STATES = ['pending', 'synced', 'error', 'deleted'] as const;
export type PushState = (typeof PUSH_STATES)[number];

/** `GET /api/events` query. */
export const listEventsQuerySchema = z.strictObject({
  from: z.iso.datetime({ offset: true }),
  to: z.iso.datetime({ offset: true }),
  sourceId: z.uuid().optional(),
  q: z.string().trim().min(1).max(100).optional(),
  limit: z.coerce.number().int().min(1).max(1000).default(200),
});
export type ListEventsQuery = z.input<typeof listEventsQuerySchema>;

/** `GET /api/events/free-busy` query. */
export const freeBusyQuerySchema = z.strictObject({
  from: z.iso.datetime({ offset: true }),
  to: z.iso.datetime({ offset: true }),
  sourceId: z.uuid().optional(),
  /** Shortest free window worth reporting, in minutes. */
  minFreeMinutes: z.coerce.number().int().min(5).max(1440).default(30),
});

export interface FreeBusyDto {
  from: string;
  to: string;
  busy: { start: string; end: string; availability: Availability }[];
  free: { start: string; end: string; minutes: number }[];
}

/** The Google connection, as the owner sees it. Never a token. */
export interface GoogleConnectionDto {
  connected: boolean;
  status: 'connected' | 'revoked' | 'error' | 'disconnected';
  accountEmail: string | null;
  scopes: string[];
  connectedAt: string | null;
  lastErrorCode: string | null;
  /** Whether the deployment has a Google OAuth client configured. */
  configured: boolean;
}

/** `GET /api/status`: the dashboard and `syncora status`. */
export interface StatusDto {
  google: GoogleConnectionDto;
  sources: SourceDto[];
  totals: { sources: number; activeSources: number; staleSources: number; events: number; pendingPushes: number };
}

/** `GET /api/connector/session?sourceId=<uuid>`. */
export const connectorSessionQuerySchema = z.strictObject({ sourceId: z.string().uuid() });
export type ConnectorSessionQuery = z.infer<typeof connectorSessionQuerySchema>;

export const CONNECTOR_CREDENTIAL_KINDS = ['personal_access_token', 'session', 'oauth', 'node'] as const;
export type ConnectorCredentialKind = (typeof CONNECTOR_CREDENTIAL_KINDS)[number];

/** What a connector learns from one cheap call: who it is, what to scan, what the server accepts. */
export interface ConnectorSessionDto {
  user: { id: string; displayName: string };
  /** `expiresAt` is the personal access token's own expiry; `null` when the credential has none the server can tell (a session). */
  credential: { kind: ConnectorCredentialKind; expiresAt: string | null };
  source: { id: string; name: string; status: SourceStatus; window: SourceWindowDto; policy: FieldPolicy };
  server: { version: string; maxSnapshotEvents: number; maxWindowDays: number; snapshotVersion: number };
}
