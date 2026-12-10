// The db tier: GET /api/connector/session and the published snapshot schema.
import type { NestFastifyApplication } from '@nestjs/platform-fastify';
import type { ConnectorSessionDto, SourceDto } from '@syncora/contract';

import { PrismaService } from '../src/prisma/prisma.service';
import { as, body, bootApp, login } from './helpers/http-app';

let app: NestFastifyApplication;
const run = `${Date.now()}`;

beforeAll(async () => {
  app = await bootApp();
});

afterAll(async () => {
  await app?.close();
});

async function makePat(session: string): Promise<{ token: string; id: string }> {
  const res = await app.inject({ method: 'POST', url: '/api/pat', headers: as(session), payload: { name: 'connector', durationValue: 30, durationUnit: 'days' } });
  expect(res.statusCode).toBe(201);
  return body<{ token: string; id: string }>(res);
}

async function makeSource(session: string, name = 'Work Outlook'): Promise<SourceDto> {
  const res = await app.inject({ method: 'POST', url: '/api/sources', headers: as(session), payload: { name } });
  expect(res.statusCode).toBe(201);
  return body<SourceDto>(res);
}

const sessionUrl = (sourceId: string) => `/api/connector/session?sourceId=${sourceId}`;

describe('GET /api/connector/session', () => {
  it('answers a PAT with the credential expiry, the window, the policy and the server limits', async () => {
    const owner = await login(app, `conn-a-${run}@example.test`, 'contributor');
    const source = await makeSource(owner);
    const pat = await makePat(owner);

    const res = await app.inject({ method: 'GET', url: sessionUrl(source.id), headers: as(pat.token) });
    expect(res.statusCode).toBe(200);
    const data = body<ConnectorSessionDto>(res);
    expect(data.credential.kind).toBe('personal_access_token');
    const expires = Date.parse(data.credential.expiresAt as string);
    expect(Math.abs(expires - (Date.now() + 30 * 86_400_000))).toBeLessThan(2 * 86_400_000);
    expect(data.user.id).toBeTruthy();
    expect(data.source).toMatchObject({
      id: source.id,
      name: 'Work Outlook',
      status: 'active',
      policy: { subjectMode: 'generic', genericTitle: 'Busy', locationMode: 'omit', privateMode: 'availability_only' },
    });
    expect(Date.parse(data.source.window.end) - Date.parse(data.source.window.start)).toBe((7 + 60 + 1) * 86_400_000);
    expect(data.server).toMatchObject({ maxSnapshotEvents: 3000, maxWindowDays: 400, snapshotVersion: 1 });
    expect(typeof data.server.version).toBe('string');

    // No token material anywhere in the body.
    const text = res.body;
    expect(text).not.toContain(pat.token);
    expect(text).not.toMatch(/pat_[A-Za-z0-9]/);
    expect(text.toLowerCase()).not.toContain('tokenhash');
    expect(text.toLowerCase()).not.toContain('token_hash');
  });

  it('answers a browser session with kind session and no expiry', async () => {
    const owner = await login(app, `conn-b-${run}@example.test`, 'contributor');
    const source = await makeSource(owner);
    const res = await app.inject({ method: 'GET', url: sessionUrl(source.id), headers: as(owner) });
    expect(res.statusCode).toBe(200);
    expect(body<ConnectorSessionDto>(res).credential).toEqual({ kind: 'session', expiresAt: null });
  });

  it('refuses an expired PAT and a revoked PAT with 401', async () => {
    const owner = await login(app, `conn-c-${run}@example.test`, 'contributor');
    const source = await makeSource(owner);
    const expired = await makePat(owner);
    const revoked = await makePat(owner);

    const prisma = app.get(PrismaService);
    await prisma.personalAccessToken.update({ where: { id: expired.id }, data: { expiresAt: new Date(Date.now() - 60_000) } });
    const revoke = await app.inject({ method: 'DELETE', url: `/api/pat/${revoked.id}`, headers: as(owner) });
    expect([200, 204]).toContain(revoke.statusCode);

    expect((await app.inject({ method: 'GET', url: sessionUrl(source.id), headers: as(expired.token) })).statusCode).toBe(401);
    expect((await app.inject({ method: 'GET', url: sessionUrl(source.id), headers: as(revoked.token) })).statusCode).toBe(401);
    expect((await app.inject({ method: 'GET', url: sessionUrl(source.id) })).statusCode).toBe(401);
  });

  it('answers 404 for another user\'s source and an unknown id, 400 for a bad id, 403 for a viewer', async () => {
    const alice = await login(app, `conn-d-${run}@example.test`, 'contributor');
    const bob = await login(app, `conn-e-${run}@example.test`, 'contributor');
    const source = await makeSource(alice);
    const bobPat = await makePat(bob);

    expect((await app.inject({ method: 'GET', url: sessionUrl(source.id), headers: as(bobPat.token) })).statusCode).toBe(404);
    expect((await app.inject({ method: 'GET', url: sessionUrl('00000000-0000-4000-8000-000000000000'), headers: as(bob) })).statusCode).toBe(404);
    expect((await app.inject({ method: 'GET', url: '/api/connector/session?sourceId=nope', headers: as(bob) })).statusCode).toBe(400);
    expect((await app.inject({ method: 'GET', url: '/api/connector/session', headers: as(bob) })).statusCode).toBe(400);
    const viewer = await login(app, `conn-f-${run}@example.test`, 'viewer');
    expect((await app.inject({ method: 'GET', url: sessionUrl(source.id), headers: as(viewer) })).statusCode).toBe(403);
  });
});

describe('GET /api/connector/snapshot.schema.json', () => {
  it('is public, served raw as a JSON Schema that rejects attendees', async () => {
    const res = await app.inject({ method: 'GET', url: '/api/connector/snapshot.schema.json' });
    expect(res.statusCode).toBe(200);
    expect(String(res.headers['content-type'])).toContain('application/schema+json');
    const schema = res.json<Record<string, unknown>>();
    expect(schema.$schema).toContain('json-schema.org');
    expect(schema.additionalProperties).toBe(false);
    expect(schema).not.toHaveProperty('data');
  });
});
