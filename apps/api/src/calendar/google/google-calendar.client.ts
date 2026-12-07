/**
 * A minimal Google OAuth 2.0 + Calendar v3 client over `fetch` (no SDK).
 *
 * Errors are classified so callers can act without reading provider text:
 * - `GoogleAuthError`: the grant is gone (revoked, expired, `invalid_grant`, 401).
 * - `GoogleRetryableError`: 429 / 5xx / network: try again later.
 * - `GoogleRequestError`: anything else (4xx), with the HTTP status.
 * No token, event content or provider message is ever put into an error message.
 */

export const GOOGLE_AUTH_URL = 'https://accounts.google.com/o/oauth2/v2/auth';
export const GOOGLE_TOKEN_URL = 'https://oauth2.googleapis.com/token';
export const GOOGLE_REVOKE_URL = 'https://oauth2.googleapis.com/revoke';
export const GOOGLE_USERINFO_URL = 'https://openidconnect.googleapis.com/v1/userinfo';
export const GOOGLE_CALENDAR_API = 'https://www.googleapis.com/calendar/v3';

/**
 * The least privilege Syncora needs: create its own secondary calendars and
 * manage events in them (`calendar.app.created`), plus the account e-mail to
 * label the connection. It can neither read nor change any other calendar.
 */
export const GOOGLE_SCOPES = ['openid', 'email', 'https://www.googleapis.com/auth/calendar.app.created'] as const;

export class GoogleAuthError extends Error {
  constructor(readonly code: string) {
    super(`Google authorization failed (${code})`);
  }
}
export class GoogleRetryableError extends Error {
  constructor(readonly status: number) {
    super(`Google is temporarily unavailable (HTTP ${status})`);
  }
}
export class GoogleRequestError extends Error {
  constructor(readonly status: number) {
    super(`Google refused the request (HTTP ${status})`);
  }
}

export interface GoogleTokens {
  accessToken: string;
  refreshToken: string | null;
  scopes: string[];
  idToken: string | null;
}

export interface GoogleEventBody {
  id?: string;
  summary: string;
  location?: string;
  start: { date?: string; dateTime?: string; timeZone?: string };
  end: { date?: string; dateTime?: string; timeZone?: string };
  transparency: 'opaque' | 'transparent';
  visibility: 'default' | 'private';
  colorId?: string;
  reminders: { useDefault: false; overrides: [] };
  extendedProperties: { private: Record<string, string> };
}

export type FetchLike = (url: string, init?: RequestInit) => Promise<Response>;

export interface GoogleClientConfig {
  clientId: string;
  clientSecret: string;
  redirectUri: string;
  fetch?: FetchLike;
  /** Waits between retries of a rate-limited call (tests pass 0). */
  retryDelaysMs?: readonly number[];
}

export class GoogleCalendarClient {
  private readonly fetch: FetchLike;
  private readonly retryDelays: readonly number[];

  constructor(private readonly config: GoogleClientConfig) {
    this.fetch = config.fetch ?? ((url, init) => fetch(url, init));
    this.retryDelays = config.retryDelaysMs ?? [1000, 3000];
  }

  /** The consent URL the owner's browser is sent to. */
  authUrl(state: string): string {
    const params = new URLSearchParams({
      client_id: this.config.clientId,
      redirect_uri: this.config.redirectUri,
      response_type: 'code',
      scope: GOOGLE_SCOPES.join(' '),
      access_type: 'offline',
      prompt: 'consent',
      include_granted_scopes: 'false',
      state,
    });
    return `${GOOGLE_AUTH_URL}?${params.toString()}`;
  }

  async exchangeCode(code: string): Promise<GoogleTokens> {
    const json = await this.tokenRequest({ grant_type: 'authorization_code', code, redirect_uri: this.config.redirectUri });
    return {
      accessToken: String(json.access_token),
      refreshToken: typeof json.refresh_token === 'string' ? json.refresh_token : null,
      scopes: typeof json.scope === 'string' ? json.scope.split(' ') : [],
      idToken: typeof json.id_token === 'string' ? json.id_token : null,
    };
  }

  async refresh(refreshToken: string): Promise<string> {
    const json = await this.tokenRequest({ grant_type: 'refresh_token', refresh_token: refreshToken });
    return String(json.access_token);
  }

  /** Best effort: Google forgets the grant. */
  async revoke(token: string): Promise<void> {
    await this.fetch(GOOGLE_REVOKE_URL, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ token }).toString(),
    }).catch(() => undefined);
  }

  async userEmail(accessToken: string): Promise<string | null> {
    const json = await this.api<{ email?: string }>(accessToken, 'GET', GOOGLE_USERINFO_URL);
    return json?.email ?? null;
  }

  async createCalendar(accessToken: string, summary: string, timeZone?: string): Promise<{ id: string; summary: string }> {
    const json = await this.api<{ id: string; summary: string }>(accessToken, 'POST', `${GOOGLE_CALENDAR_API}/calendars`, {
      summary,
      description: 'Managed by Syncora: one-way copy of selected Outlook events. Changes here are overwritten.',
      ...(timeZone ? { timeZone } : {}),
    });
    if (!json) throw new GoogleRequestError(502);
    return { id: json.id, summary: json.summary };
  }

  /** `true` when the calendar exists and this grant can see it. */
  async calendarExists(accessToken: string, calendarId: string): Promise<boolean> {
    try {
      await this.api(accessToken, 'GET', `${GOOGLE_CALENDAR_API}/calendars/${encodeURIComponent(calendarId)}`);
      return true;
    } catch (error) {
      if (error instanceof GoogleRequestError && (error.status === 404 || error.status === 403)) return false;
      throw error;
    }
  }

  async deleteCalendar(accessToken: string, calendarId: string): Promise<void> {
    try {
      await this.api(accessToken, 'DELETE', `${GOOGLE_CALENDAR_API}/calendars/${encodeURIComponent(calendarId)}`);
    } catch (error) {
      if (error instanceof GoogleRequestError && (error.status === 404 || error.status === 410)) return;
      throw error;
    }
  }

  /** Inserts with a client-chosen id; `409` (already there) is reported as `exists`. */
  async insertEvent(accessToken: string, calendarId: string, event: GoogleEventBody): Promise<'created' | 'exists'> {
    try {
      await this.api(accessToken, 'POST', `${GOOGLE_CALENDAR_API}/calendars/${encodeURIComponent(calendarId)}/events?sendUpdates=none`, event);
      return 'created';
    } catch (error) {
      if (error instanceof GoogleRequestError && error.status === 409) return 'exists';
      throw error;
    }
  }

  /** Replaces the event; `missing` when it no longer exists. */
  async updateEvent(accessToken: string, calendarId: string, eventId: string, event: GoogleEventBody): Promise<'updated' | 'missing'> {
    try {
      const { id: _id, ...body } = event;
      await this.api(accessToken, 'PUT', `${GOOGLE_CALENDAR_API}/calendars/${encodeURIComponent(calendarId)}/events/${encodeURIComponent(eventId)}?sendUpdates=none`, body);
      return 'updated';
    } catch (error) {
      if (error instanceof GoogleRequestError && (error.status === 404 || error.status === 410)) return 'missing';
      throw error;
    }
  }

  /** Deletes the event; an already-gone event counts as deleted. */
  async deleteEvent(accessToken: string, calendarId: string, eventId: string): Promise<void> {
    try {
      await this.api(accessToken, 'DELETE', `${GOOGLE_CALENDAR_API}/calendars/${encodeURIComponent(calendarId)}/events/${encodeURIComponent(eventId)}?sendUpdates=none`);
    } catch (error) {
      if (error instanceof GoogleRequestError && (error.status === 404 || error.status === 410)) return;
      throw error;
    }
  }

  private async tokenRequest(params: Record<string, string>): Promise<Record<string, unknown>> {
    let res: Response;
    try {
      res = await this.fetch(GOOGLE_TOKEN_URL, {
        method: 'POST',
        headers: { 'content-type': 'application/x-www-form-urlencoded' },
        body: new URLSearchParams({ client_id: this.config.clientId, client_secret: this.config.clientSecret, ...params }).toString(),
      });
    } catch {
      throw new GoogleRetryableError(0);
    }
    const json = (await res.json().catch(() => ({}))) as Record<string, unknown>;
    if (res.ok) return json;
    if (res.status === 400 || res.status === 401) {
      const code = typeof json.error === 'string' && /^[a-z_]{1,40}$/.test(json.error) ? json.error : 'invalid_grant';
      throw new GoogleAuthError(code);
    }
    if (res.status === 429 || res.status >= 500) throw new GoogleRetryableError(res.status);
    throw new GoogleRequestError(res.status);
  }

  private async api<T = unknown>(accessToken: string, method: string, url: string, body?: unknown): Promise<T | null> {
    for (let attempt = 0; ; attempt++) {
      let res: Response;
      try {
        res = await this.fetch(url, {
          method,
          headers: { authorization: `Bearer ${accessToken}`, ...(body !== undefined ? { 'content-type': 'application/json' } : {}) },
          ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
        });
      } catch {
        if (attempt < this.retryDelays.length) {
          await sleep(this.retryDelays[attempt]!);
          continue;
        }
        throw new GoogleRetryableError(0);
      }
      if (res.ok) {
        if (res.status === 204) return null;
        const text = await res.text();
        return text ? (JSON.parse(text) as T) : null;
      }
      if (res.status === 401) throw new GoogleAuthError('unauthorized');
      const rateLimited = res.status === 429 || (res.status === 403 && (await isRateLimit(res)));
      if (rateLimited || res.status >= 500) {
        if (attempt < this.retryDelays.length) {
          await sleep(this.retryDelays[attempt]!);
          continue;
        }
        throw new GoogleRetryableError(res.status);
      }
      throw new GoogleRequestError(res.status);
    }
  }
}

async function isRateLimit(res: Response): Promise<boolean> {
  const json = (await res.clone().json().catch(() => null)) as { error?: { errors?: { reason?: string }[] } } | null;
  const reason = json?.error?.errors?.[0]?.reason;
  return reason === 'rateLimitExceeded' || reason === 'userRateLimitExceeded';
}

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
