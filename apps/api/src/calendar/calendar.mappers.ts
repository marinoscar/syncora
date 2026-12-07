import type { CalendarEvent, CalendarPush, CalendarSnapshot, CalendarSource } from '@prisma/client';
import type { Availability, EventDto, PushRunDto, PushState, PushStatus, PushTrigger, SnapshotRunDto, SnapshotRunStatus, SourceDto, SourceKind, SourceStatus } from '@syncora/contract';

const iso = (d: Date | null): string | null => (d ? d.toISOString() : null);

/** Whether a source has had no snapshot for `staleAfterHours` (or never had one, an hour after creation). */
export function isStale(source: Pick<CalendarSource, 'lastSnapshotAt' | 'staleAfterHours' | 'createdAt' | 'status'>, now = Date.now()): boolean {
  if (source.status !== 'active') return false;
  const reference = source.lastSnapshotAt ?? source.createdAt;
  const grace = source.lastSnapshotAt ? source.staleAfterHours * 3_600_000 : 3_600_000;
  return now - reference.getTime() > grace;
}

export function toSourceDto(source: CalendarSource, eventCount = 0, now = Date.now()): SourceDto {
  return {
    id: source.id,
    name: source.name,
    kind: source.kind as SourceKind,
    status: source.status as SourceStatus,
    subjectMode: source.subjectMode as SourceDto['subjectMode'],
    genericTitle: source.genericTitle,
    locationMode: source.locationMode as SourceDto['locationMode'],
    privateMode: source.privateMode as SourceDto['privateMode'],
    pastDays: source.pastDays,
    futureDays: source.futureDays,
    pushIntervalMinutes: source.pushIntervalMinutes,
    staleAfterHours: source.staleAfterHours,
    destinationCalendarId: source.destinationCalendarId,
    destinationCalendarName: source.destinationCalendarName,
    lastSnapshotAt: iso(source.lastSnapshotAt),
    lastCompleteSnapshotAt: iso(source.lastCompleteSnapshotAt),
    lastPushAt: iso(source.lastPushAt),
    lastPushStatus: (source.lastPushStatus as PushStatus | null) ?? null,
    eventCount,
    stale: isStale(source, now),
    createdAt: source.createdAt.toISOString(),
    updatedAt: source.updatedAt.toISOString(),
  };
}

export function toSnapshotDto(run: CalendarSnapshot, pushJobId?: string | null): SnapshotRunDto {
  return {
    id: run.id,
    sourceId: run.sourceId,
    status: run.status as SnapshotRunStatus,
    complete: run.complete,
    windowStart: run.windowStart.toISOString(),
    windowEnd: run.windowEnd.toISOString(),
    received: run.received,
    added: run.added,
    updated: run.updated,
    deleted: run.deleted,
    unchanged: run.unchanged,
    clientName: run.clientName,
    clientVersion: run.clientVersion,
    errorCode: run.errorCode,
    createdAt: run.createdAt.toISOString(),
    ...(pushJobId !== undefined ? { pushJobId } : {}),
  };
}

export function toPushDto(run: CalendarPush): PushRunDto {
  return {
    id: run.id,
    sourceId: run.sourceId,
    trigger: run.trigger as PushTrigger,
    status: run.status as PushStatus,
    created: run.created,
    updated: run.updated,
    deleted: run.deleted,
    failed: run.failed,
    errorCode: run.errorCode,
    startedAt: run.startedAt.toISOString(),
    finishedAt: iso(run.finishedAt),
  };
}

export function toEventDto(event: CalendarEvent, genericTitle: string): EventDto {
  return {
    id: event.id,
    sourceId: event.sourceId,
    start: event.start,
    end: event.end,
    allDay: event.allDay,
    timeZone: event.timeZone,
    title: event.subject ?? genericTitle,
    subject: event.subject,
    location: event.location,
    availability: event.availability as Availability,
    private: event.isPrivate,
    recurring: event.isRecurring,
    pushState: event.pushState as PushState,
  };
}
