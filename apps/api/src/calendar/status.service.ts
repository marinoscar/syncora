import { Injectable } from '@nestjs/common';
import type { GoogleConnectionDto, PushRunDto, StatusDto } from '@syncora/contract';

import { PrismaService } from '../prisma/prisma.service';
import { toPushDto } from './calendar.mappers';
import { SourcesService } from './sources.service';

/** Whether the deployment has a Google OAuth client to connect Calendar with. */
export function googleConfigured(): boolean {
  return Boolean(process.env.GOOGLE_CLIENT_ID && process.env.GOOGLE_CLIENT_SECRET);
}

/** The dashboard's (and `syncora status`'s) one call. */
@Injectable()
export class StatusService {
  constructor(
    private readonly prisma: PrismaService,
    private readonly sources: SourcesService,
  ) {}

  async google(userId: string): Promise<GoogleConnectionDto> {
    const row = await this.prisma.forUser({ userId }).googleConnection.findFirst({});
    return {
      connected: row?.status === 'connected',
      status: (row?.status as GoogleConnectionDto['status'] | undefined) ?? 'disconnected',
      accountEmail: row?.accountEmail ?? null,
      scopes: row?.scopes ?? [],
      connectedAt: row?.connectedAt.toISOString() ?? null,
      lastErrorCode: row?.lastErrorCode ?? null,
      configured: googleConfigured(),
    };
  }

  async pushes(userId: string, sourceId: string, limit = 50): Promise<PushRunDto[]> {
    const runs = await this.prisma.forUser({ userId }).calendarPush.findMany({ where: { sourceId }, orderBy: { startedAt: 'desc' }, take: limit });
    return runs.map(toPushDto);
  }

  async status(userId: string): Promise<StatusDto> {
    const [google, sources, pendingPushes] = await Promise.all([
      this.google(userId),
      this.sources.list(userId),
      this.prisma.forUser({ userId }).calendarEvent.count({ where: { pushState: 'pending' } }),
    ]);
    return {
      google,
      sources,
      totals: {
        sources: sources.length,
        activeSources: sources.filter((s) => s.status === 'active').length,
        staleSources: sources.filter((s) => s.stale).length,
        events: sources.reduce((n, s) => n + s.eventCount, 0),
        pendingPushes,
      },
    };
  }
}
