import { Injectable, Logger, type OnModuleInit } from '@nestjs/common';
import type { CalendarEvent, CalendarSource } from '@prisma/client';
import { JobHandlerRegistry, type Job, type JobHandler } from '@marinoscar/platform-api/jobs';
import { SystemSettingsService } from '@marinoscar/platform-api/settings';
import type { PushStatus } from '@syncora/contract';

import { PrismaService } from '../../prisma/prisma.service';
import { GoogleAuthError, GoogleRequestError, GoogleRetryableError, type GoogleCalendarClient } from '../google/google-calendar.client';
import { googleEventIdFor, toGoogleEvent } from '../google/google-event.mapper';
import { GoogleService } from '../google/google.service';
import { CALENDAR_PUSH_JOB, type PushJobPayload } from './push-queue';

/** Longer than any push; a crashed process frees the source after it. */
const PUSH_LEASE_MS = 15 * 60 * 1000;
const BATCH = 100;

export interface PushOutcome {
  status: PushStatus | 'skipped';
  created: number;
  updated: number;
  deleted: number;
  failed: number;
  errorCode: string | null;
}

/**
 * Pushes one source's pending events to its Google calendar (VISION §5,
 * "Google Calendar adapter"). Server only: it holds the user's Google token.
 *
 * - Ensures the destination calendar exists (creates "Syncora — <source>"
 *   with the `calendar.app.created` grant; recreates it if the owner deleted it).
 * - Creates, updates and deletes only events it created, with deterministic
 *   ids (a retried insert answers 409, never a duplicate).
 * - A rate limit or outage stops the run as `partial` and the job retries;
 *   a refused grant marks the connection revoked and stops.
 * - Logs counts and codes only.
 */
@Injectable()
export class CalendarPushHandler implements JobHandler, OnModuleInit {
  readonly type = CALENDAR_PUSH_JOB;
  readonly label = 'Push calendar events to Google';
  readonly profile = { maxRuntimeMs: 15 * 60_000, maxAttempts: 5 };
  private readonly logger = new Logger(CalendarPushHandler.name);

  constructor(
    private readonly registry: JobHandlerRegistry,
    private readonly prisma: PrismaService,
    private readonly google: GoogleService,
    private readonly settings: SystemSettingsService,
  ) {}

  onModuleInit(): void {
    this.registry.register(this);
  }

  async process(job: Job): Promise<void> {
    const payload = job.payload as unknown as PushJobPayload;
    const outcome = await this.push(payload, job.id);
    this.logger.log(
      `job ${job.id} source ${payload.sourceId}: ${outcome.status} created=${outcome.created} updated=${outcome.updated} deleted=${outcome.deleted} failed=${outcome.failed}${outcome.errorCode ? ` code=${outcome.errorCode}` : ''}`,
    );
    if (outcome.errorCode === 'PUSH_BUSY') {
      // Another push of this source is running; retry so this snapshot's changes are not left waiting for the schedule.
      throw new Error('Another push of this source is running; retrying');
    }
    if (outcome.status === 'partial' && outcome.errorCode === 'GOOGLE_UNAVAILABLE') {
      throw new Error('Google temporarily unavailable; the push will be retried');
    }
  }

  async push(payload: PushJobPayload, jobId: string | null = null): Promise<PushOutcome> {
    const { userId, sourceId } = payload;
    const skipped: PushOutcome = { status: 'skipped', created: 0, updated: 0, deleted: 0, failed: 0, errorCode: null };
    const source = await this.prisma.calendarSource.findFirst({ where: { id: sourceId, userId } });
    if (!source || source.status !== 'active') return skipped;
    if ((await this.settings.getNamespace('syncora')).pushPaused) return skipped;
    if (!(await this.google.isConnected(userId))) return skipped;

    // One push per source at a time: claim the lease atomically, or leave it to the push that holds it.
    const now = new Date();
    const claimed = await this.prisma.calendarSource.updateMany({
      where: { id: sourceId, userId, OR: [{ pushLockedUntil: null }, { pushLockedUntil: { lt: now } }] },
      data: { pushLockedUntil: new Date(now.getTime() + PUSH_LEASE_MS) },
    });
    if (claimed.count === 0) return { ...skipped, errorCode: 'PUSH_BUSY' };
    try {
      return await this.pushLocked(payload, source, jobId);
    } finally {
      await this.prisma.calendarSource.updateMany({ where: { id: sourceId }, data: { pushLockedUntil: null } });
    }
  }

  private async pushLocked(payload: PushJobPayload, source: CalendarSource, jobId: string | null): Promise<PushOutcome> {
    const { userId, sourceId } = payload;
    const run = await this.prisma.calendarPush.create({ data: { userId, sourceId, trigger: payload.trigger, status: 'running', jobId } });
    const outcome: PushOutcome = { status: 'succeeded', created: 0, updated: 0, deleted: 0, failed: 0, errorCode: null };
    try {
      const token = await this.google.accessToken(userId);
      const client = this.google.client();
      const calendarId = await this.ensureCalendar(client, token, source);
      let cursor: string | undefined;
      for (;;) {
        const batch: CalendarEvent[] = await this.prisma.calendarEvent.findMany({
          where: { userId, sourceId, pushState: 'pending', ...(cursor ? { id: { gt: cursor } } : {}) },
          orderBy: { id: 'asc' },
          take: BATCH,
        });
        if (batch.length === 0) break;
        for (const event of batch) await this.pushOne(client, token, calendarId, source, event, outcome);
        cursor = batch[batch.length - 1]!.id;
      }
      if (outcome.failed > 0) outcome.status = 'partial';
    } catch (error) {
      if (error instanceof GoogleAuthError) {
        outcome.status = 'failed';
        outcome.errorCode = 'GOOGLE_AUTH';
      } else if (error instanceof GoogleRetryableError) {
        outcome.status = 'partial';
        outcome.errorCode = 'GOOGLE_UNAVAILABLE';
      } else if (error instanceof GoogleRequestError) {
        outcome.status = 'failed';
        outcome.errorCode = `GOOGLE_HTTP_${error.status}`;
      } else {
        outcome.status = 'failed';
        outcome.errorCode = 'INTERNAL';
        this.logger.error(`push ${run.id} failed: ${error instanceof Error ? error.constructor.name : 'error'}`);
      }
    }
    const finishedAt = new Date();
    await this.prisma.calendarPush.update({
      where: { id: run.id },
      data: { status: outcome.status, created: outcome.created, updated: outcome.updated, deleted: outcome.deleted, failed: outcome.failed, errorCode: outcome.errorCode, finishedAt },
    });
    await this.prisma.calendarSource.update({ where: { id: sourceId }, data: { lastPushAt: finishedAt, lastPushStatus: outcome.status } });
    return outcome;
  }

  /** The source's destination calendar, created (or recreated) when missing. */
  private async ensureCalendar(client: GoogleCalendarClient, token: string, source: CalendarSource): Promise<string> {
    if (source.destinationCalendarId && (await client.calendarExists(token, source.destinationCalendarId))) return source.destinationCalendarId;
    const created = await client.createCalendar(token, `Syncora — ${source.name}`);
    await this.prisma.$transaction([
      this.prisma.calendarSource.update({ where: { id: source.id }, data: { destinationCalendarId: created.id, destinationCalendarName: created.summary } }),
      // A new calendar holds nothing yet: every live event is pending again, deleted ones are done.
      this.prisma.calendarEvent.updateMany({ where: { sourceId: source.id, deletedAt: null }, data: { pushState: 'pending', googleEventId: null, googleCalendarId: null, pushedFingerprint: null } }),
      this.prisma.calendarEvent.updateMany({ where: { sourceId: source.id, deletedAt: { not: null } }, data: { pushState: 'deleted', googleEventId: null, googleCalendarId: null } }),
    ]);
    source.destinationCalendarId = created.id;
    return created.id;
  }

  private async pushOne(client: GoogleCalendarClient, token: string, calendarId: string, source: CalendarSource, event: CalendarEvent, outcome: PushOutcome): Promise<void> {
    try {
      if (event.deletedAt) {
        if (event.googleEventId) await client.deleteEvent(token, event.googleCalendarId ?? calendarId, event.googleEventId);
        await this.prisma.calendarEvent.update({ where: { id: event.id }, data: { pushState: 'deleted', googleEventId: null, pushErrorCode: null, pushedAt: new Date() } });
        outcome.deleted++;
        return;
      }
      const body = toGoogleEvent(event, source.genericTitle);
      const eventId = event.googleEventId ?? googleEventIdFor(event.sourceId, event.externalId);
      let created = false;
      if (event.googleEventId) {
        const result = await client.updateEvent(token, calendarId, eventId, body);
        if (result === 'missing') {
          await client.insertEvent(token, calendarId, { ...body, id: eventId });
          created = true;
        }
      } else {
        const result = await client.insertEvent(token, calendarId, body);
        if (result === 'exists') await client.updateEvent(token, calendarId, eventId, body);
        created = result === 'created';
      }
      await this.prisma.calendarEvent.update({
        where: { id: event.id },
        data: { pushState: 'synced', googleEventId: eventId, googleCalendarId: calendarId, pushedFingerprint: event.fingerprint, pushErrorCode: null, pushedAt: new Date() },
      });
      if (created) outcome.created++;
      else outcome.updated++;
    } catch (error) {
      if (error instanceof GoogleRequestError) {
        outcome.failed++;
        await this.prisma.calendarEvent.update({ where: { id: event.id }, data: { pushState: 'error', pushErrorCode: `GOOGLE_HTTP_${error.status}` } });
        return;
      }
      throw error;
    }
  }
}
