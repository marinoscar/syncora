import { Module } from '@nestjs/common';

import { EventsController } from './events.controller';
import { EventsService } from './events.service';
import { SnapshotsController } from './snapshots.controller';
import { SnapshotsService } from './snapshots.service';
import { SourcesController } from './sources.controller';
import { SourcesService } from './sources.service';
import { StatusService } from './status.service';
import { CalendarHistoryPurgeHandler, CalendarHistoryPurgeTask } from './sync/history-purge.job';
import { CalendarJobsQueue } from './sync/push-queue';

/**
 * Syncora's calendar domain: sources and field policies, snapshot ingest and
 * reconciliation, events, Google Calendar and the push jobs.
 */
@Module({
  controllers: [SourcesController, SnapshotsController, EventsController],
  providers: [SourcesService, SnapshotsService, EventsService, StatusService, CalendarJobsQueue, CalendarHistoryPurgeHandler, CalendarHistoryPurgeTask],
  exports: [SourcesService, EventsService, StatusService, SnapshotsService, CalendarJobsQueue],
})
export class CalendarModule {}
