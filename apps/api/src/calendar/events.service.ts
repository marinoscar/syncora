import { Injectable } from '@nestjs/common';
import type { Prisma } from '@prisma/client';
import type { Availability, EventDto, FreeBusyDto } from '@syncora/contract';

import { PrismaService } from '../prisma/prisma.service';
import { toEventDto } from './calendar.mappers';

export interface ListEventsInput {
  from: string;
  to: string;
  sourceId?: string;
  q?: string;
  limit?: number;
}

export interface FreeBusyInput {
  from: string;
  to: string;
  sourceId?: string;
  minFreeMinutes?: number;
}

/**
 * The owner's synchronized events, exactly as their field policies stored
 * them: what the web app previews, the CLI lists and the MCP tools read.
 * A search only ever matches stored (policy-allowed) subjects and locations.
 */
@Injectable()
export class EventsService {
  constructor(private readonly prisma: PrismaService) {}

  async list(userId: string, input: ListEventsInput): Promise<EventDto[]> {
    const db = this.prisma.forUser({ userId });
    const where: Prisma.CalendarEventWhereInput = {
      deletedAt: null,
      startAt: { lt: new Date(input.to) },
      endAt: { gt: new Date(input.from) },
      ...(input.sourceId ? { sourceId: input.sourceId } : {}),
      ...(input.q
        ? { OR: [{ subject: { contains: input.q, mode: 'insensitive' } }, { location: { contains: input.q, mode: 'insensitive' } }] }
        : {}),
    };
    const [events, sources] = await Promise.all([
      db.calendarEvent.findMany({ where, orderBy: [{ startAt: 'asc' }, { id: 'asc' }], take: Math.min(input.limit ?? 200, 1000) }),
      db.calendarSource.findMany({ select: { id: true, genericTitle: true } }),
    ]);
    const titleOf = new Map(sources.map((s) => [s.id, s.genericTitle]));
    return events.map((e) => toEventDto(e, titleOf.get(e.sourceId) ?? 'Busy'));
  }

  /** Merged busy intervals (everything not `free`) and the free windows between them. */
  async freeBusy(userId: string, input: FreeBusyInput): Promise<FreeBusyDto> {
    const events = await this.prisma.forUser({ userId }).calendarEvent.findMany({
      where: {
        deletedAt: null,
        availability: { not: 'free' },
        startAt: { lt: new Date(input.to) },
        endAt: { gt: new Date(input.from) },
        ...(input.sourceId ? { sourceId: input.sourceId } : {}),
      },
      select: { startAt: true, endAt: true, availability: true },
      orderBy: { startAt: 'asc' },
    });
    return computeFreeBusy(
      events.map((e) => ({ start: e.startAt.getTime(), end: e.endAt.getTime(), availability: e.availability as Availability })),
      Date.parse(input.from),
      Date.parse(input.to),
      input.minFreeMinutes ?? 30,
    );
  }
}

const RANK: Record<Availability, number> = { out_of_office: 5, busy: 4, working_elsewhere: 3, tentative: 2, unknown: 1, free: 0 };

/** Pure: merges overlapping busy intervals (keeping the strongest availability) and lists the gaps. */
export function computeFreeBusy(
  intervals: { start: number; end: number; availability: Availability }[],
  from: number,
  to: number,
  minFreeMinutes: number,
): FreeBusyDto {
  const clipped = intervals
    .map((i) => ({ ...i, start: Math.max(i.start, from), end: Math.min(i.end, to) }))
    .filter((i) => i.end > i.start)
    .sort((a, b) => a.start - b.start);
  const busy: { start: number; end: number; availability: Availability }[] = [];
  for (const i of clipped) {
    const last = busy[busy.length - 1];
    if (last && i.start <= last.end) {
      last.end = Math.max(last.end, i.end);
      if (RANK[i.availability] > RANK[last.availability]) last.availability = i.availability;
    } else busy.push({ ...i });
  }
  const free: FreeBusyDto['free'] = [];
  let cursor = from;
  for (const b of [...busy, { start: to, end: to, availability: 'free' as Availability }]) {
    const minutes = Math.floor((b.start - cursor) / 60_000);
    if (minutes >= minFreeMinutes) free.push({ start: new Date(cursor).toISOString(), end: new Date(b.start).toISOString(), minutes });
    cursor = Math.max(cursor, b.end);
  }
  return {
    from: new Date(from).toISOString(),
    to: new Date(to).toISOString(),
    busy: busy.map((b) => ({ start: new Date(b.start).toISOString(), end: new Date(b.end).toISOString(), availability: b.availability })),
    free,
  };
}
