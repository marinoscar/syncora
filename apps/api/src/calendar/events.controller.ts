import { Controller, Get, Query } from '@nestjs/common';
import { ApiTags } from '@nestjs/swagger';
import { Auth, CurrentUser } from '@marinoscar/platform-api/identity';

import { FreeBusyQueryDto, ListEventsQueryDto } from './calendar.dto';
import { CALENDAR_READ } from './calendar.permissions';
import { EventsService } from './events.service';
import { StatusService } from './status.service';

/** The owner's synchronized events, free/busy time and overall status. */
@ApiTags('Events')
@Controller()
export class EventsController {
  constructor(
    private readonly events: EventsService,
    private readonly status: StatusService,
  ) {}

  @Get('events')
  @Auth({ permissions: [CALENDAR_READ] })
  list(@CurrentUser('id') userId: string, @Query() query: ListEventsQueryDto) {
    return this.events.list(userId, query);
  }

  @Get('events/free-busy')
  @Auth({ permissions: [CALENDAR_READ] })
  freeBusy(@CurrentUser('id') userId: string, @Query() query: FreeBusyQueryDto) {
    return this.events.freeBusy(userId, query);
  }

  @Get('status')
  @Auth({ permissions: [CALENDAR_READ] })
  overall(@CurrentUser('id') userId: string) {
    return this.status.status(userId);
  }
}
