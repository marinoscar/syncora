import { Module } from '@nestjs/common';
import { UserCredentialsModule } from '@marinoscar/platform-api/credentials';

import { ConnectorController } from './connector.controller';
import { ConnectorService } from './connector.service';
import { EventsController } from './events.controller';
import { EventsService } from './events.service';
import { GoogleController } from './google/google.controller';
import { GoogleService } from './google/google.service';
import { SnapshotsController } from './snapshots.controller';
import { SnapshotsService } from './snapshots.service';
import { SourcesController } from './sources.controller';
import { SourcesService } from './sources.service';
import { StatusService } from './status.service';
import { CalendarHistoryPurgeHandler, CalendarHistoryPurgeTask } from './sync/history-purge.job';
import { CalendarPushHandler } from './sync/push.job';
import { CalendarJobsQueue } from './sync/push-queue';
import { CalendarPushScheduleHandler, CalendarPushScheduleTask } from './sync/push-schedule.task';
import { CalendarRemoveSyncedHandler } from './sync/remove-synced.job';

/**
 * Syncora's calendar domain: sources and field policies, snapshot ingest and
 * reconciliation, events, the Google connection and the push jobs.
 */
@Module({
  imports: [UserCredentialsModule],
  controllers: [ConnectorController, SourcesController, SnapshotsController, EventsController, GoogleController],
  providers: [
    SourcesService,
    ConnectorService,
    SnapshotsService,
    EventsService,
    StatusService,
    GoogleService,
    CalendarJobsQueue,
    CalendarPushHandler,
    CalendarRemoveSyncedHandler,
    CalendarPushScheduleHandler,
    CalendarPushScheduleTask,
    CalendarHistoryPurgeHandler,
    CalendarHistoryPurgeTask,
  ],
  exports: [SourcesService, EventsService, StatusService, SnapshotsService, CalendarJobsQueue, GoogleService],
})
export class CalendarModule {}
