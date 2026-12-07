import { createHmac, randomBytes, timingSafeEqual } from 'node:crypto';

import { BadRequestException, Injectable, Logger, Optional, ServiceUnavailableException } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { UserCredentialsService } from '@marinoscar/platform-api/credentials';
import { NotificationsService } from '@marinoscar/platform-api/notifications';

import { PrismaService } from '../../prisma/prisma.service';
import { GOOGLE_REVOKED_EVENT } from '../calendar.notifications';
import { GOOGLE_CALENDAR_CREDENTIAL_NAME, GOOGLE_CALENDAR_CREDENTIAL_PURPOSE } from './google.credentials';
import { GoogleAuthError, GoogleCalendarClient, type FetchLike } from './google-calendar.client';

/** The path Google sends the owner back to (registered as a redirect URI in Google Cloud). */
export const GOOGLE_CALLBACK_PATH = '/api/google/oauth/callback';
const STATE_TTL_MS = 10 * 60_000;


/**
 * The owner's Google Calendar connection: the OAuth dance, the refresh token
 * in the encrypted per-user credential store, access tokens for the jobs, and
 * revocation. The deployment's Google OAuth client (`GOOGLE_CLIENT_ID`,
 * `GOOGLE_CLIENT_SECRET`, the same one sign-in uses) asks for the
 * `calendar.app.created` scope on top. Never returns or logs a token.
 */
@Injectable()
export class GoogleService {
  private readonly logger = new Logger(GoogleService.name);
  private fetchImpl?: FetchLike;

  constructor(
    private readonly prisma: PrismaService,
    private readonly credentials: UserCredentialsService,
    private readonly config: ConfigService,
    @Optional() private readonly notifications?: NotificationsService,
  ) {}

  /** Test seam: route every Google call through this function. */
  useFetch(fetchImpl: FetchLike | undefined): void {
    this.fetchImpl = fetchImpl;
  }

  appUrl(): string {
    return (this.config.get<string>('appUrl') ?? process.env.APP_URL ?? 'http://localhost:3535').replace(/\/+$/, '');
  }

  configured(): boolean {
    return Boolean(process.env.GOOGLE_CLIENT_ID && process.env.GOOGLE_CLIENT_SECRET);
  }

  client(): GoogleCalendarClient {
    const clientId = process.env.GOOGLE_CLIENT_ID;
    const clientSecret = process.env.GOOGLE_CLIENT_SECRET;
    if (!clientId || !clientSecret) throw new ServiceUnavailableException({ message: 'Google is not configured on this deployment', code: 'GOOGLE_NOT_CONFIGURED' });
    return new GoogleCalendarClient({
      clientId,
      clientSecret,
      redirectUri: `${this.appUrl()}${GOOGLE_CALLBACK_PATH}`,
      ...(this.fetchImpl ? { fetch: this.fetchImpl, retryDelaysMs: [0, 0] } : {}),
    });
  }

  /** Step 1: the consent URL for this user, with a signed, expiring state. */
  connectUrl(userId: string, now = Date.now()): string {
    return this.client().authUrl(this.signState(userId, now));
  }

  /**
   * Step 2 (the public callback): verifies the state, exchanges the code,
   * stores the refresh token and the connection. Returns where to send the
   * browser next.
   */
  async completeConnect(code: string | undefined, state: string | undefined, error: string | undefined, now = Date.now()): Promise<string> {
    const back = (status: string) => `${this.appUrl()}/google?status=${status}`;
    const userId = state ? this.verifyState(state, now) : null;
    if (!userId) return back('invalid_state');
    if (error || !code) return back('denied');
    const client = this.client();
    try {
      const tokens = await client.exchangeCode(code);
      if (!tokens.refreshToken) return back('no_refresh_token');
      if (!tokens.scopes.some((s) => s.endsWith('/auth/calendar.app.created'))) return back('scope_missing');
      const email = await client.userEmail(tokens.accessToken).catch(() => null);
      await this.credentials.setSecret(userId, GOOGLE_CALENDAR_CREDENTIAL_PURPOSE, GOOGLE_CALENDAR_CREDENTIAL_NAME, tokens.refreshToken);
      await this.prisma.googleConnection.upsert({
        where: { userId },
        create: { userId, status: 'connected', accountEmail: email, scopes: tokens.scopes, connectedAt: new Date(now) },
        update: { status: 'connected', accountEmail: email, scopes: tokens.scopes, connectedAt: new Date(now), lastErrorCode: null },
      });
      this.logger.log(`user ${userId} connected Google Calendar`);
      return back('connected');
    } catch (err) {
      this.logger.warn(`Google connect failed for user ${userId}: ${err instanceof Error ? `${err.constructor.name}: ${err.message}` : "error"}`);
      return back('failed');
    }
  }

  /** Revokes the grant at Google (best effort), forgets the token and marks the connection. */
  async disconnect(userId: string): Promise<void> {
    const token = await this.credentials.getSecret(userId, GOOGLE_CALENDAR_CREDENTIAL_PURPOSE, GOOGLE_CALENDAR_CREDENTIAL_NAME);
    if (token && this.configured()) await this.client().revoke(token);
    await this.credentials.deleteSecret(userId, GOOGLE_CALENDAR_CREDENTIAL_PURPOSE, GOOGLE_CALENDAR_CREDENTIAL_NAME);
    await this.prisma.googleConnection.updateMany({ where: { userId }, data: { status: 'disconnected', lastErrorCode: null } });
  }

  async isConnected(userId: string): Promise<boolean> {
    return (await this.prisma.googleConnection.count({ where: { userId, status: 'connected' } })) > 0;
  }

  /**
   * A fresh access token for the user's jobs. When Google refuses the grant,
   * marks the connection `revoked`, notifies the owner once and throws
   * `GoogleAuthError`.
   */
  async accessToken(userId: string): Promise<string> {
    const refreshToken = await this.credentials.getSecret(userId, GOOGLE_CALENDAR_CREDENTIAL_PURPOSE, GOOGLE_CALENDAR_CREDENTIAL_NAME);
    if (!refreshToken) {
      await this.markRevoked(userId, 'missing_token');
      throw new GoogleAuthError('missing_token');
    }
    try {
      return await this.client().refresh(refreshToken);
    } catch (error) {
      if (error instanceof GoogleAuthError) await this.markRevoked(userId, error.code);
      throw error;
    }
  }

  /** Marks the connection revoked; the first time, tells the owner (after the write). */
  async markRevoked(userId: string, code: string): Promise<void> {
    const { count } = await this.prisma.googleConnection.updateMany({
      where: { userId, status: 'connected' },
      data: { status: 'revoked', lastErrorCode: code.slice(0, 64) },
    });
    if (count > 0 && this.notifications) {
      await this.notifications.notifyNow(GOOGLE_REVOKED_EVENT, userId, { reconnectUrl: `${this.appUrl()}/google` });
    }
  }

  private stateKey(): Buffer {
    const secret = process.env.JWT_SECRET;
    if (!secret) throw new ServiceUnavailableException('JWT_SECRET is not set');
    return createHmac('sha256', secret).update('syncora.google-oauth-state').digest();
  }

  signState(userId: string, now = Date.now()): string {
    const payload = `${userId}.${now + STATE_TTL_MS}.${randomBytes(12).toString('base64url')}`;
    const mac = createHmac('sha256', this.stateKey()).update(payload).digest('base64url');
    return `${Buffer.from(payload).toString('base64url')}.${mac}`;
  }

  /** The user id a state was issued to, or `null` when it is forged, malformed or expired. */
  verifyState(state: string, now = Date.now()): string | null {
    const [encoded, mac] = state.split('.');
    if (!encoded || !mac) return null;
    const payload = Buffer.from(encoded, 'base64url').toString('utf8');
    const expected = createHmac('sha256', this.stateKey()).update(payload).digest();
    const given = Buffer.from(mac, 'base64url');
    if (given.length !== expected.length || !timingSafeEqual(given, expected)) return null;
    const [userId, exp] = payload.split('.');
    if (!userId || !exp || Number(exp) < now) return null;
    return userId;
  }

  assertConfigured(): void {
    if (!this.configured()) throw new BadRequestException({ message: 'Google is not configured on this deployment', code: 'GOOGLE_NOT_CONFIGURED' });
  }
}
