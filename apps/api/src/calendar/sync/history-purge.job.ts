import { Injectable, Logger, type OnModuleInit } from '@nestjs/common';
import { Cron, CronExpression } from '@nestjs/schedule';
import { JobHandlerRegistry, JobsService, enqueueHousekeepingJob, type Job, type JobHandler } from '@marinoscar/platform-api/jobs';

import { PrismaService } from '../../prisma/prisma.service';

/** The job type. Permanent once jobs of this type exist: never rename it. */
export const CALENDAR_HISTORY_PURGE_JOB = 'calendar.history-purge';

/** Snapshot and push history older than this is deleted. */
export const HISTORY_RETENTION_DAYS = 90;
/** Tombstones of deleted events (already removed from Google, or never pushed) older than this are deleted. */
export const TOMBSTONE_RETENTION_DAYS = 30;

/**
 * Retention (VISION §7): deletes old snapshot and push history and the
 * tombstones of events whose deletion was already applied in Google. Server
 * only; content-free (it logs counts).
 */
@Injectable()
export class CalendarHistoryPurgeHandler implements JobHandler, OnModuleInit {
  readonly type = CALENDAR_HISTORY_PURGE_JOB;
  readonly label = 'Purge old calendar sync history';
  readonly profile = { maxRuntimeMs: 5 * 60_000, maxAttempts: 3 };
  private readonly logger = new Logger(CalendarHistoryPurgeHandler.name);

  constructor(
    private readonly registry: JobHandlerRegistry,
    private readonly prisma: PrismaService,
  ) {}

  onModuleInit(): void {
    this.registry.register(this);
  }

  async process(job: Job, now = new Date()): Promise<void> {
    const history = new Date(now.getTime() - HISTORY_RETENTION_DAYS * 86_400_000);
    const tombstones = new Date(now.getTime() - TOMBSTONE_RETENTION_DAYS * 86_400_000);
    const snapshots = await this.prisma.calendarSnapshot.deleteMany({ where: { createdAt: { lt: history } } });
    const pushes = await this.prisma.calendarPush.deleteMany({ where: { startedAt: { lt: history } } });
    const events = await this.prisma.calendarEvent.deleteMany({
      where: { deletedAt: { lt: tombstones }, OR: [{ pushState: 'deleted' }, { googleEventId: null }] },
    });
    this.logger.log(`job ${job.id}: purged ${snapshots.count} snapshot(s), ${pushes.count} push(es), ${events.count} event tombstone(s)`);
  }
}

/** The nightly trigger: only enqueues. */
@Injectable()
export class CalendarHistoryPurgeTask {
  private readonly logger = new Logger(CalendarHistoryPurgeTask.name);

  constructor(
    private readonly jobs: JobsService,
    private readonly prisma: PrismaService,
  ) {}

  @Cron(CronExpression.EVERY_DAY_AT_4AM)
  async handleCron(): Promise<void> {
    await enqueueHousekeepingJob({ jobs: this.jobs, prisma: this.prisma, logger: this.logger, type: CALENDAR_HISTORY_PURGE_JOB, what: 'calendar history purge' });
  }
}
