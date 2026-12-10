import { createHash } from 'node:crypto';

import { BadRequestException, Injectable, Logger, NotFoundException } from '@nestjs/common';
import type { CalendarSnapshot, Prisma } from '@prisma/client';
import {
  applyFieldPolicy,
  canonicalEvent,
  describeIssues,
  instantOf,
  planReconcile,
  snapshotSchema,
  type FieldPolicy,
  type FilteredEvent,
  type IncomingEvent,
  type SnapshotRunDto,
} from '@syncora/contract';

import { PrismaService } from '../prisma/prisma.service';
import { toSnapshotDto } from './calendar.mappers';
import { CalendarJobsQueue } from './sync/push-queue';

/** SHA-256 of an event's canonical managed fields. */
export function fingerprintOf(event: FilteredEvent): string {
  return createHash('sha256').update(canonicalEvent(event)).digest('hex');
}

const IDEMPOTENCY_KEY = /^[A-Za-z0-9._:-]{8,128}$/;

/**
 * Snapshot ingest (VISION §5, "Syncora service"): validates a connector's
 * snapshot strictly, re-applies the source's field policy, reconciles it
 * against the stored events in one transaction and, after the commit,
 * enqueues a push when the owner has connected Google. Never logs content.
 */
@Injectable()
export class SnapshotsService {
  private readonly logger = new Logger(SnapshotsService.name);

  constructor(
    private readonly prisma: PrismaService,
    private readonly queue: CalendarJobsQueue,
  ) {}

  async ingest(userId: string, sourceId: string, raw: unknown, idempotencyKey?: string): Promise<SnapshotRunDto> {
    if (idempotencyKey !== undefined && !IDEMPOTENCY_KEY.test(idempotencyKey)) {
      throw new BadRequestException({ message: 'Idempotency-Key must be 8-128 characters of [A-Za-z0-9._:-]', code: 'INVALID_IDEMPOTENCY_KEY' });
    }
    const db = this.prisma.forUser({ userId });
    const source = await db.calendarSource.findFirst({ where: { id: sourceId } });
    if (!source) throw new NotFoundException('Source not found');

    if (idempotencyKey) {
      const previous = await db.calendarSnapshot.findFirst({ where: { sourceId, idempotencyKey } });
      if (previous) return { ...toSnapshotDto(previous), status: 'replayed' };
    }

    const parsed = snapshotSchema.safeParse(raw);
    if (!parsed.success) {
      throw new BadRequestException({ message: 'Invalid snapshot', code: 'INVALID_SNAPSHOT', details: { issues: describeIssues(parsed.error) } });
    }
    const snapshot = parsed.data;
    const policy: FieldPolicy = {
      subjectMode: source.subjectMode as FieldPolicy['subjectMode'],
      genericTitle: source.genericTitle,
      locationMode: source.locationMode as FieldPolicy['locationMode'],
      privateMode: source.privateMode as FieldPolicy['privateMode'],
    };
    const incoming: IncomingEvent[] = snapshot.events.map((event) => {
      const filtered = applyFieldPolicy(event, policy);
      return { event: filtered, fingerprint: fingerprintOf(filtered) };
    });
    const now = new Date();

    const run = await this.prisma.$transaction(
      async (tx) => {
        const stored = await tx.calendarEvent.findMany({
          where: { userId, sourceId },
          select: { id: true, externalId: true, fingerprint: true, startAt: true, deletedAt: true, googleEventId: true },
        });
        const live = stored.filter((s) => s.deletedAt === null);
        const byExternalId = new Map(stored.map((s) => [s.externalId, s]));
        const plan = planReconcile({
          stored: live.map((s) => ({ externalId: s.externalId, fingerprint: s.fingerprint, startAt: s.startAt.getTime() })),
          incoming,
          window: snapshot.window,
          complete: snapshot.complete,
        });

        const fresh: Prisma.CalendarEventCreateManyInput[] = [];
        for (const item of plan.add) {
          const tombstone = byExternalId.get(item.event.id);
          if (tombstone) {
            // Seen before and deleted: revive it.
            await tx.calendarEvent.update({ where: { id: tombstone.id }, data: { ...eventColumns(item), deletedAt: null, lastSeenAt: now, pushState: 'pending', pushErrorCode: null } });
          } else {
            fresh.push({ userId, sourceId, externalId: item.event.id, ...eventColumns(item), firstSeenAt: now, lastSeenAt: now, pushState: 'pending' });
          }
        }
        if (fresh.length > 0) await tx.calendarEvent.createMany({ data: fresh });
        for (const item of plan.update) {
          await tx.calendarEvent.update({
            where: { sourceId_externalId: { sourceId, externalId: item.event.id } },
            data: { ...eventColumns(item), lastSeenAt: now, pushState: 'pending', pushErrorCode: null },
          });
        }
        if (plan.unchanged.length > 0) {
          await tx.calendarEvent.updateMany({ where: { userId, sourceId, externalId: { in: plan.unchanged } }, data: { lastSeenAt: now } });
        }
        if (plan.delete.length > 0) {
          // Pushed ones wait for the push job to delete them in Google; the others are done.
          await tx.calendarEvent.updateMany({
            where: { userId, sourceId, externalId: { in: plan.delete }, googleEventId: { not: null } },
            data: { deletedAt: now, pushState: 'pending', pushErrorCode: null },
          });
          await tx.calendarEvent.updateMany({
            where: { userId, sourceId, externalId: { in: plan.delete }, googleEventId: null },
            data: { deletedAt: now, pushState: 'deleted' },
          });
        }
        const created: CalendarSnapshot = await tx.calendarSnapshot.create({
          data: {
            userId,
            sourceId,
            status: 'applied',
            complete: snapshot.complete,
            windowStart: new Date(snapshot.window.start),
            windowEnd: new Date(snapshot.window.end),
            received: snapshot.events.length,
            added: plan.add.length,
            updated: plan.update.length,
            deleted: plan.delete.length,
            unchanged: plan.unchanged.length,
            idempotencyKey: idempotencyKey ?? null,
            clientName: snapshot.client?.name ?? null,
            clientVersion: snapshot.client?.version ?? null,
          },
        });
        await tx.calendarSource.update({
          where: { id: sourceId },
          data: { lastSnapshotAt: now, ...(snapshot.complete ? { lastCompleteSnapshotAt: now } : {}) },
        });
        return created;
      },
      { timeout: 60_000, maxWait: 10_000 },
    );

    const changed = run.added + run.updated + run.deleted > 0;
    let pushJobId: string | null = null;
    const connected = (await this.prisma.googleConnection.count({ where: { userId, status: 'connected' } })) > 0;
    if (source.status === 'active' && connected && changed) {
      pushJobId = await this.queue.enqueuePush({ userId, sourceId, trigger: 'snapshot' });
    }
    this.logger.log(
      `snapshot ${run.id} source ${sourceId}: received=${run.received} added=${run.added} updated=${run.updated} deleted=${run.deleted} unchanged=${run.unchanged} complete=${run.complete}`,
    );
    return toSnapshotDto(run, pushJobId);
  }

  async list(userId: string, sourceId: string, limit = 50): Promise<SnapshotRunDto[]> {
    const db = this.prisma.forUser({ userId });
    if (!(await db.calendarSource.findFirst({ where: { id: sourceId }, select: { id: true } }))) throw new NotFoundException('Source not found');
    const runs = await db.calendarSnapshot.findMany({ where: { sourceId }, orderBy: { createdAt: 'desc' }, take: Math.min(Math.max(limit, 1), 200) });
    return runs.map((r) => toSnapshotDto(r));
  }
}

function eventColumns(item: IncomingEvent) {
  const e = item.event;
  return {
    start: e.start,
    end: e.end,
    startAt: new Date(instantOf(e.start, e.allDay)),
    endAt: new Date(instantOf(e.end, e.allDay)),
    allDay: e.allDay,
    timeZone: e.timeZone,
    subject: e.subject,
    location: e.location,
    availability: e.availability,
    isPrivate: e.private,
    isRecurring: e.recurring,
    fingerprint: item.fingerprint,
  };
}
