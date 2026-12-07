import { Module } from '@nestjs/common';

import { SourcesController } from './sources.controller';
import { SourcesService } from './sources.service';
import { CalendarHistoryPurgeHandler, CalendarHistoryPurgeTask } from './sync/history-purge.job';

/**
 * Syncora's calendar domain: sources and field policies, snapshot ingest and
 * reconciliation, events, Google Calendar and the push jobs.
 */
@Module({
  controllers: [SourcesController],
  providers: [SourcesService, CalendarHistoryPurgeHandler, CalendarHistoryPurgeTask],
  exports: [SourcesService],
})
export class CalendarModule {}
