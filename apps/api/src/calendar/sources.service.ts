import { Injectable, NotFoundException } from '@nestjs/common';
import type { CreateSourceInput, SourceDto, SourceWindowDto, UpdateSourceInput } from '@syncora/contract';
import { DEFAULT_FIELD_POLICY } from '@syncora/contract';

import { PrismaService } from '../prisma/prisma.service';
import { toSourceDto } from './calendar.mappers';

/**
 * The owner's calendar sources and their field policies. Every query goes
 * through `forUser()`, so a source is only ever read or written by its owner.
 */
@Injectable()
export class SourcesService {
  constructor(private readonly prisma: PrismaService) {}

  async list(userId: string): Promise<SourceDto[]> {
    const db = this.prisma.forUser({ userId });
    const [sources, counts] = await Promise.all([
      db.calendarSource.findMany({ orderBy: { createdAt: 'asc' } }),
      db.calendarEvent.groupBy({ by: ['sourceId'], where: { deletedAt: null }, _count: { _all: true } }),
    ]);
    const countOf = new Map(counts.map((c) => [c.sourceId, c._count._all]));
    return sources.map((s) => toSourceDto(s, countOf.get(s.id) ?? 0));
  }

  async get(userId: string, id: string): Promise<SourceDto> {
    const db = this.prisma.forUser({ userId });
    const source = await db.calendarSource.findFirst({ where: { id } });
    if (!source) throw new NotFoundException('Source not found');
    const eventCount = await db.calendarEvent.count({ where: { sourceId: id, deletedAt: null } });
    return toSourceDto(source, eventCount);
  }

  async create(userId: string, input: CreateSourceInput): Promise<SourceDto> {
    const source = await this.prisma.forUser({ userId }).calendarSource.create({
      data: {
        userId,
        name: input.name,
        kind: input.kind ?? 'outlook_desktop',
        subjectMode: input.subjectMode ?? DEFAULT_FIELD_POLICY.subjectMode,
        genericTitle: input.genericTitle ?? DEFAULT_FIELD_POLICY.genericTitle,
        locationMode: input.locationMode ?? DEFAULT_FIELD_POLICY.locationMode,
        privateMode: input.privateMode ?? DEFAULT_FIELD_POLICY.privateMode,
        ...(input.pastDays !== undefined ? { pastDays: input.pastDays } : {}),
        ...(input.futureDays !== undefined ? { futureDays: input.futureDays } : {}),
        ...(input.pushIntervalMinutes !== undefined ? { pushIntervalMinutes: input.pushIntervalMinutes } : {}),
        ...(input.staleAfterHours !== undefined ? { staleAfterHours: input.staleAfterHours } : {}),
      },
    });
    return toSourceDto(source, 0);
  }

  async update(userId: string, id: string, patch: UpdateSourceInput): Promise<SourceDto> {
    const db = this.prisma.forUser({ userId });
    const { count } = await db.calendarSource.updateMany({ where: { id }, data: patch });
    if (count === 0) throw new NotFoundException('Source not found');
    return this.get(userId, id);
  }

  /**
   * Deletes the source and everything Syncora holds for it. Events already
   * pushed to Google stay there unless the owner removed them first
   * (`POST /api/sources/:id/remove-synced`).
   */
  async remove(userId: string, id: string): Promise<void> {
    const { count } = await this.prisma.forUser({ userId }).calendarSource.deleteMany({ where: { id } });
    if (count === 0) throw new NotFoundException('Source not found');
  }

  /** The window the connector should scan now: `[today - pastDays, today + futureDays)`, UTC midnights. */
  async window(userId: string, id: string, now = new Date()): Promise<SourceWindowDto> {
    const source = await this.prisma.forUser({ userId }).calendarSource.findFirst({ where: { id }, select: { pastDays: true, futureDays: true } });
    if (!source) throw new NotFoundException('Source not found');
    return computeWindow(source.pastDays, source.futureDays, now);
  }
}

/** `[midnight(now) - pastDays, midnight(now) + futureDays + 1)` in UTC. */
export function computeWindow(pastDays: number, futureDays: number, now: Date): SourceWindowDto {
  const midnight = Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate());
  return {
    start: new Date(midnight - pastDays * 86_400_000).toISOString(),
    end: new Date(midnight + (futureDays + 1) * 86_400_000).toISOString(),
  };
}
