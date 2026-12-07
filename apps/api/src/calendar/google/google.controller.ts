import { Controller, Get, HttpCode, Param, ParseUUIDPipe, Post, Query, Res } from '@nestjs/common';
import { ApiTags } from '@nestjs/swagger';
import { Auth, CurrentUser, Public } from '@marinoscar/platform-api/identity';
import type { FastifyReply } from 'fastify';

import { CALENDAR_READ, CALENDAR_WRITE } from '../calendar.permissions';
import { StatusService } from '../status.service';
import { CalendarJobsQueue } from '../sync/push-queue';
import { SourcesService } from '../sources.service';
import { GoogleService } from './google.service';

/** The owner's Google Calendar connection, and the sync actions on a source. */
@ApiTags('Google')
@Controller()
export class GoogleController {
  constructor(
    private readonly google: GoogleService,
    private readonly status: StatusService,
    private readonly queue: CalendarJobsQueue,
    private readonly sources: SourcesService,
  ) {}

  @Get('google')
  @Auth({ permissions: [CALENDAR_READ] })
  connection(@CurrentUser('id') userId: string) {
    return this.status.google(userId);
  }

  /** Step 1: where to send the browser to grant Syncora its calendar. */
  @Post('google/connect')
  @HttpCode(200)
  @Auth({ permissions: [CALENDAR_WRITE] })
  connect(@CurrentUser('id') userId: string) {
    this.google.assertConfigured();
    return { url: this.google.connectUrl(userId) };
  }

  /**
   * Step 2: Google sends the browser back here. Public on purpose (a browser
   * redirect carries no bearer token): the signed, expiring `state` names the
   * user, and nothing but a redirect is ever answered.
   */
  @Get('google/oauth/callback')
  @Public()
  async callback(
    @Res() reply: FastifyReply,
    @Query('code') code?: string,
    @Query('state') state?: string,
    @Query('error') error?: string,
  ): Promise<void> {
    const location = this.google.configured() ? await this.google.completeConnect(code, state, error) : `${this.google.appUrl()}/google?status=not_configured`;
    await reply.status(302).header('location', location).header('cache-control', 'no-store').send();
  }

  @Post('google/disconnect')
  @HttpCode(204)
  @Auth({ permissions: [CALENDAR_WRITE] })
  async disconnect(@CurrentUser('id') userId: string): Promise<void> {
    await this.google.disconnect(userId);
  }

  /** Push this source to Google now. */
  @Post('sources/:id/sync')
  @HttpCode(202)
  @Auth({ permissions: [CALENDAR_WRITE] })
  async syncNow(@CurrentUser('id') userId: string, @Param('id', ParseUUIDPipe) sourceId: string) {
    await this.sources.get(userId, sourceId);
    if (!(await this.google.isConnected(userId))) return { queued: false, reason: 'GOOGLE_NOT_CONNECTED', jobId: null };
    return { queued: true, reason: null, jobId: await this.queue.enqueuePush({ userId, sourceId, trigger: 'manual' }) };
  }

  /** This source's push history, newest first. */
  @Get('sources/:id/pushes')
  @Auth({ permissions: [CALENDAR_READ] })
  async pushes(@CurrentUser('id') userId: string, @Param('id', ParseUUIDPipe) sourceId: string) {
    await this.sources.get(userId, sourceId);
    return this.status.pushes(userId, sourceId);
  }

  /** Delete this source's Syncora calendar in Google and pause the source (optionally delete the source too). */
  @Post('sources/:id/remove-synced')
  @HttpCode(202)
  @Auth({ permissions: [CALENDAR_WRITE] })
  async removeSynced(@CurrentUser('id') userId: string, @Param('id', ParseUUIDPipe) sourceId: string, @Query('deleteSource') deleteSource?: string) {
    await this.sources.get(userId, sourceId);
    return { jobId: await this.queue.enqueueRemoveSynced({ userId, sourceId, deleteSource: deleteSource === 'true' }) };
  }
}
