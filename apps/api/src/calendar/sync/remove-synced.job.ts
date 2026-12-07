import { Injectable, Logger, type OnModuleInit } from '@nestjs/common';
import { JobHandlerRegistry, type Job, type JobHandler } from '@marinoscar/platform-api/jobs';

import { PrismaService } from '../../prisma/prisma.service';
import { GoogleAuthError } from '../google/google-calendar.client';
import { GoogleService } from '../google/google.service';
import { CALENDAR_REMOVE_SYNCED_JOB, type RemoveSyncedJobPayload } from './push-queue';

/**
 * "Remove synchronized data" (VISION §4, step 8): deletes the source's
 * Syncora calendar in Google (it only ever holds Syncora-managed events),
 * pauses the source, and forgets the mappings; with `deleteSource`, deletes
 * the source and everything Syncora stored for it. Server only.
 */
@Injectable()
export class CalendarRemoveSyncedHandler implements JobHandler, OnModuleInit {
  readonly type = CALENDAR_REMOVE_SYNCED_JOB;
  readonly label = 'Remove synchronized calendar data';
  readonly profile = { maxRuntimeMs: 5 * 60_000, maxAttempts: 5 };
  private readonly logger = new Logger(CalendarRemoveSyncedHandler.name);

  constructor(
    private readonly registry: JobHandlerRegistry,
    private readonly prisma: PrismaService,
    private readonly google: GoogleService,
  ) {}

  onModuleInit(): void {
    this.registry.register(this);
  }

  async process(job: Job): Promise<void> {
    await this.remove(job.payload as unknown as RemoveSyncedJobPayload);
    this.logger.log(`job ${job.id}: removed synchronized data`);
  }

  async remove({ userId, sourceId, deleteSource }: RemoveSyncedJobPayload): Promise<void> {
    const source = await this.prisma.calendarSource.findFirst({ where: { id: sourceId, userId } });
    if (!source) return;
    if (source.destinationCalendarId && (await this.google.isConnected(userId))) {
      try {
        const token = await this.google.accessToken(userId);
        await this.google.client().deleteCalendar(token, source.destinationCalendarId);
      } catch (error) {
        // A revoked grant cannot delete anything; the owner can delete the calendar in Google.
        if (!(error instanceof GoogleAuthError)) throw error;
      }
    }
    if (deleteSource) {
      await this.prisma.calendarSource.deleteMany({ where: { id: sourceId, userId } });
      return;
    }
    await this.prisma.$transaction([
      this.prisma.calendarSource.update({ where: { id: sourceId }, data: { status: 'paused', destinationCalendarId: null, destinationCalendarName: null } }),
      this.prisma.calendarEvent.deleteMany({ where: { sourceId, deletedAt: { not: null } } }),
      this.prisma.calendarEvent.updateMany({ where: { sourceId }, data: { pushState: 'pending', googleEventId: null, googleCalendarId: null, pushedFingerprint: null, pushErrorCode: null } }),
    ]);
  }
}
