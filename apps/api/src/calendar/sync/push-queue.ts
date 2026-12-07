import { Injectable, Logger } from '@nestjs/common';
import { JobsService, registerJobReason } from '@marinoscar/platform-api/jobs';
import type { PushTrigger } from '@syncora/contract';

/** The push job type. Permanent once jobs of this type exist: never rename it. */
export const CALENDAR_PUSH_JOB = 'calendar.push';
/** The "remove synchronized data" job type. Permanent. */
export const CALENDAR_REMOVE_SYNCED_JOB = 'calendar.remove-synced';

/** Job reasons (permanent once rows carry them). */
export const SYNC_REASON = 'sync';
registerJobReason({ id: SYNC_REASON, label: 'Calendar synchronization' });

/** What a push job carries: identifiers only, never event content. */
export interface PushJobPayload {
  userId: string;
  sourceId: string;
  trigger: PushTrigger;
}

/** What a remove-synced job carries. */
export interface RemoveSyncedJobPayload {
  userId: string;
  sourceId: string;
  /** Delete the source itself once its Google events are gone. */
  deleteSource: boolean;
}

/**
 * Enqueues the calendar jobs. One active push per source (the queue dedups on
 * the subject), so a burst of snapshots and a scheduled tick collapse into one.
 */
@Injectable()
export class CalendarJobsQueue {
  private readonly logger = new Logger(CalendarJobsQueue.name);

  constructor(private readonly jobs: JobsService) {}

  async enqueuePush(payload: PushJobPayload): Promise<string> {
    const job = await this.jobs.enqueue({
      type: CALENDAR_PUSH_JOB,
      reason: SYNC_REASON,
      subjectType: 'calendar_source',
      subjectId: payload.sourceId,
      payload: { ...payload },
    });
    this.logger.debug(`push queued for source ${payload.sourceId} (${payload.trigger}): job ${job.id}`);
    return job.id;
  }

  async enqueueRemoveSynced(payload: RemoveSyncedJobPayload): Promise<string> {
    const job = await this.jobs.enqueue({
      type: CALENDAR_REMOVE_SYNCED_JOB,
      reason: SYNC_REASON,
      subjectType: 'calendar_source',
      subjectId: payload.sourceId,
      payload: { ...payload },
    });
    return job.id;
  }
}
