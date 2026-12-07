import { Body, Controller, Get, Headers, Param, ParseUUIDPipe, Post, Query } from '@nestjs/common';
import { ApiBody, ApiHeader, ApiTags } from '@nestjs/swagger';
import { Auth, CurrentUser } from '@marinoscar/platform-api/identity';

import { CALENDAR_READ, CALENDAR_WRITE } from './calendar.permissions';
import { SnapshotsService } from './snapshots.service';

/**
 * `POST /api/sources/:id/snapshots`: where a connector submits a filtered,
 * bounded snapshot. Authenticate with a personal access token
 * (`Authorization: Bearer pat_...`). The body is validated strictly by the
 * service (`@syncora/contract` `snapshotSchema`): an unknown field rejects it.
 */
@ApiTags('Snapshots')
@Controller('sources/:id/snapshots')
export class SnapshotsController {
  constructor(private readonly snapshots: SnapshotsService) {}

  @Post()
  @Auth({ permissions: [CALENDAR_WRITE] })
  @ApiHeader({ name: 'Idempotency-Key', required: false, description: 'Retry-safe key (8-128 chars); a repeated key returns the first result.' })
  @ApiBody({ description: 'A calendar snapshot (see @syncora/contract snapshotSchema).', schema: { type: 'object' } })
  ingest(
    @CurrentUser('id') userId: string,
    @Param('id', ParseUUIDPipe) sourceId: string,
    @Body() body: unknown,
    @Headers('idempotency-key') idempotencyKey?: string,
  ) {
    return this.snapshots.ingest(userId, sourceId, body, idempotencyKey);
  }

  @Get()
  @Auth({ permissions: [CALENDAR_READ] })
  list(@CurrentUser('id') userId: string, @Param('id', ParseUUIDPipe) sourceId: string, @Query('limit') limit?: string) {
    return this.snapshots.list(userId, sourceId, limit ? Number.parseInt(limit, 10) || 50 : 50);
  }
}
