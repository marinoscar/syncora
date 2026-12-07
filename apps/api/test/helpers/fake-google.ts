// An in-memory Google OAuth + Calendar v3, behind a `fetch`-shaped function,
// for the push tests. It records every call so a test can prove what Syncora
// did (and did not) touch.
interface FakeEvent {
  id: string;
  body: Record<string, unknown>;
}
interface FakeCalendar {
  id: string;
  summary: string;
  events: Map<string, FakeEvent>;
}

export class FakeGoogle {
  readonly calendars = new Map<string, FakeCalendar>();
  readonly calls: { method: string; path: string }[] = [];
  refreshToken = 'refresh-token-1';
  revoked = false;
  /** Fail the next N Calendar API calls with this status. */
  failNext: { status: number; count: number; reason?: string } | null = null;
  private seq = 0;

  /** A calendar the owner made themselves, with an event Syncora must never touch. */
  seedForeign(): void {
    this.calendars.set('primary', { id: 'primary', summary: 'Personal', events: new Map([['mine', { id: 'mine', body: { summary: 'Dentist' } }]]) });
  }

  fetch = async (url: string, init?: RequestInit): Promise<Response> => {
    const u = new URL(url);
    const method = init?.method ?? 'GET';
    this.calls.push({ method, path: u.pathname });
    const json = (status: number, body?: unknown) =>
      new Response(body === undefined ? null : JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });

    if (u.hostname === 'oauth2.googleapis.com' && u.pathname === '/token') {
      const form = new URLSearchParams(String(init?.body));
      if (form.get('grant_type') === 'authorization_code') {
        if (form.get('code') !== 'good-code') return json(400, { error: 'invalid_grant' });
        return json(200, { access_token: 'access-1', refresh_token: this.refreshToken, scope: 'openid https://www.googleapis.com/auth/userinfo.email https://www.googleapis.com/auth/calendar.app.created', id_token: 'x' });
      }
      if (this.revoked || form.get('refresh_token') !== this.refreshToken) return json(400, { error: 'invalid_grant' });
      return json(200, { access_token: 'access-2' });
    }
    if (u.hostname === 'oauth2.googleapis.com' && u.pathname === '/revoke') {
      this.revoked = true;
      return json(200, {});
    }
    if (u.hostname === 'openidconnect.googleapis.com') return json(200, { email: 'owner@example.test' });

    if (this.failNext && this.failNext.count > 0) {
      this.failNext.count--;
      const { status, reason } = this.failNext;
      return json(status, { error: { errors: [{ reason: reason ?? 'backendError' }] } });
    }
    const parts = u.pathname.replace('/calendar/v3/', '').split('/').map(decodeURIComponent);
    // calendars
    if (parts[0] === 'calendars' && parts.length === 1 && method === 'POST') {
      const body = JSON.parse(String(init?.body)) as { summary: string };
      const id = `cal${++this.seq}@group.calendar.google.com`;
      this.calendars.set(id, { id, summary: body.summary, events: new Map() });
      return json(200, { id, summary: body.summary });
    }
    const calendar = this.calendars.get(parts[1] ?? '');
    if (parts[0] === 'calendars' && parts.length === 2) {
      if (!calendar) return json(404, {});
      if (method === 'DELETE') {
        this.calendars.delete(calendar.id);
        return new Response(null, { status: 204 });
      }
      return json(200, { id: calendar.id, summary: calendar.summary });
    }
    if (parts[2] === 'events') {
      if (!calendar) return json(404, {});
      const eventId = parts[3];
      if (method === 'POST') {
        const body = JSON.parse(String(init?.body)) as { id: string };
        if (calendar.events.has(body.id)) return json(409, {});
        calendar.events.set(body.id, { id: body.id, body });
        return json(200, body);
      }
      if (!eventId || !calendar.events.has(eventId)) return json(404, {});
      if (method === 'PUT') {
        calendar.events.set(eventId, { id: eventId, body: JSON.parse(String(init?.body)) as Record<string, unknown> });
        return json(200, {});
      }
      if (method === 'DELETE') {
        calendar.events.delete(eventId);
        return new Response(null, { status: 204 });
      }
    }
    return json(400, {});
  };

  /** Every Syncora-created event, across calendars (the foreign `primary` excluded). */
  syncoraEvents(): Record<string, unknown>[] {
    return [...this.calendars.values()].filter((c) => c.id !== 'primary').flatMap((c) => [...c.events.values()].map((e) => e.body));
  }
}
