// Helpers for the db tier: the whole app booted against a real, migrated and
// seeded PostgreSQL, driven through HTTP with the non-production test login.
import type { NestFastifyApplication } from '@nestjs/platform-fastify';

import { createApp } from '../../src/main';

export async function bootApp(): Promise<NestFastifyApplication> {
  const app = await createApp();
  await app.init();
  await app.getHttpAdapter().getInstance().ready();
  return app;
}

export async function login(app: NestFastifyApplication, email: string, role: 'admin' | 'contributor' | 'viewer'): Promise<string> {
  const res = await app.inject({ method: 'POST', url: '/api/auth/test/login', payload: { email, role } });
  if (res.statusCode !== 302) throw new Error(`test login for ${email} answered ${res.statusCode}`);
  const token = new URL(String(res.headers.location)).searchParams.get('token');
  if (!token) throw new Error(`test login for ${email} returned no token`);
  return token;
}

export const as = (token: string) => ({ authorization: `Bearer ${token}` });

/** A success body, unwrapped from the host core's `{ data, meta }` envelope. */
export const body = <T,>(res: { json: <U>() => U }): T => res.json<{ data: T }>().data;
