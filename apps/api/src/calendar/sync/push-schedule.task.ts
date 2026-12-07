import { Injectable, Logger, type OnModuleInit } from '@nestjs/common';
import { Cron, CronExpression } from '@nestjs/schedule';
import { JobHandlerRegistry, JobsService, enqueueHousekeepingJob, type Job, type JobHandler } from '@marinoscar/platform-api/jobs';
import { SystemSettingsService } from '@marinoscar/platform-api/settings';

import { PrismaService } from '../../prisma/prisma.service';
import { CalendarJobsQueue } from './push-queue';

/** The scheduler job type. Permanent once jobs of this type exist. */
export const CALENDAR_PUSH_SCHEDULE_JOB = 'calendar.push-schedule';

/**
 * Finds the active sources of connected users that are due a push (their
 * interval elapsed, or events are pending) and enqueues one push per source
 * (the queue dedups an already-queued one). No Google I/O here.
 */
@Injectable()
export class CalendarPushScheduleHandler implements JobHandler, OnModuleInit {
  readonly type = CALENDAR_PUSH_SCHEDULE_JOB;
  readonly label = 'Schedule calendar pushes';
  readonly profile = { maxRuntimeMs: 2 * 60_000, maxAttempts: 2 };
  private readonly logger = new Logger(CalendarPushScheduleHandler.name);

  constructor(
    private readonly registry: JobHandlerRegistry,
    private readonly prisma: PrismaService,
    private readonly queue: CalendarJobsQueue,
    private readonly settings: SystemSettingsService,
  ) {}

  onModuleInit(): void {
    this.registry.register(this);
  }

  async process(job: Job): Promise<void> {
    if ((await this.settings.getNamespace('syncora')).pushPaused) return;
    const due = await this.dueSources(new Date());
    for (const source of due) await this.queue.enqueuePush({ userId: source.userId, sourceId: source.id, trigger: 'schedule' });
    if (due.length > 0) this.logger.log(`job ${job.id}: queued ${due.length} scheduled push(es)`);
  }

  /** Active sources of connected users whose push interval elapsed or that have pending events. */
  async dueSources(now: Date): Promise<{ id: string; userId: string }[]> {
    const sources = await this.prisma.calendarSource.findMany({
      where: { status: 'active', user: { googleConnection: { status: 'connected' } } },
      select: { id: true, userId: true, lastPushAt: true, pushIntervalMinutes: true },
    });
    if (sources.length === 0) return [];
    const pending = new Set(
      (await this.prisma.calendarEvent.groupBy({ by: ['sourceId'], where: { pushState: 'pending', sourceId: { in: sources.map((s) => s.id) } } })).map(
        (g) => g.sourceId,
      ),
    );
    return sources.filter((s) => pending.has(s.id) || !s.lastPushAt || now.getTime() - s.lastPushAt.getTime() >= s.pushIntervalMinutes * 60_000);
  }
}

/** Every 10 minutes: only enqueues the scheduler job. */
@Injectable()
export class CalendarPushScheduleTask {
  private readonly logger = new Logger(CalendarPushScheduleTask.name);

  constructor(
    private readonly jobs: JobsService,
    private readonly prisma: PrismaService,
  ) {}

  @Cron(CronExpression.EVERY_10_MINUTES)
  async handleCron(): Promise<void> {
    await enqueueHousekeepingJob({ jobs: this.jobs, prisma: this.prisma, logger: this.logger, type: CALENDAR_PUSH_SCHEDULE_JOB, what: 'calendar push schedule' });
  }
}
