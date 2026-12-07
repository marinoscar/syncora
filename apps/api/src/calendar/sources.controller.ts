import { Body, Controller, Delete, Get, HttpCode, Param, ParseUUIDPipe, Patch, Post } from '@nestjs/common';
import { ApiTags } from '@nestjs/swagger';
import { Auth, CurrentUser } from '@marinoscar/platform-api/identity';

import { CALENDAR_READ, CALENDAR_WRITE } from './calendar.permissions';
import { CreateSourceDto, UpdateSourceDto } from './calendar.dto';
import { SourcesService } from './sources.service';

/**
 * `/api/sources`: the signed-in user's calendar sources and field policies.
 * Works with a session or a personal access token (`Authorization: Bearer pat_...`).
 */
@ApiTags('Sources')
@Controller('sources')
export class SourcesController {
  constructor(private readonly sources: SourcesService) {}

  @Get()
  @Auth({ permissions: [CALENDAR_READ] })
  list(@CurrentUser('id') userId: string) {
    return this.sources.list(userId);
  }

  @Post()
  @Auth({ permissions: [CALENDAR_WRITE] })
  create(@CurrentUser('id') userId: string, @Body() body: CreateSourceDto) {
    return this.sources.create(userId, body);
  }

  @Get(':id')
  @Auth({ permissions: [CALENDAR_READ] })
  get(@CurrentUser('id') userId: string, @Param('id', ParseUUIDPipe) id: string) {
    return this.sources.get(userId, id);
  }

  /** The window the connector should scan now. */
  @Get(':id/window')
  @Auth({ permissions: [CALENDAR_READ] })
  window(@CurrentUser('id') userId: string, @Param('id', ParseUUIDPipe) id: string) {
    return this.sources.window(userId, id);
  }

  @Patch(':id')
  @Auth({ permissions: [CALENDAR_WRITE] })
  update(@CurrentUser('id') userId: string, @Param('id', ParseUUIDPipe) id: string, @Body() body: UpdateSourceDto) {
    return this.sources.update(userId, id, body);
  }

  @Delete(':id')
  @HttpCode(204)
  @Auth({ permissions: [CALENDAR_WRITE] })
  async remove(@CurrentUser('id') userId: string, @Param('id', ParseUUIDPipe) id: string): Promise<void> {
    await this.sources.remove(userId, id);
  }
}
