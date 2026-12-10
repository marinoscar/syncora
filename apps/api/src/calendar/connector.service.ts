import { Injectable, NotFoundException } from '@nestjs/common';
import { resolveApiVersion } from '@marinoscar/platform-api/host';
import type { AuthCredentialInfo } from '@marinoscar/platform-api/identity';
import { MAX_SNAPSHOT_EVENTS, MAX_WINDOW_DAYS, SNAPSHOT_VERSION, type ConnectorSessionDto, type FieldPolicy, type SourceStatus } from '@syncora/contract';

import { PrismaService } from '../prisma/prisma.service';
import { computeWindow } from './sources.service';

/**
 * `GET /api/connector/session`: the one cheap call a connector makes to check
 * its token and learn what to scan. Returns ids, names, dates and counts only;
 * never the token, its hash or any event content.
 */
@Injectable()
export class ConnectorService {
  constructor(private readonly prisma: PrismaService) {}

  async session(userId: string, sourceId: string, credential: AuthCredentialInfo | null, now = new Date()): Promise<ConnectorSessionDto> {
    const source = await this.prisma.forUser({ userId }).calendarSource.findFirst({ where: { id: sourceId } });
    if (!source) throw new NotFoundException('Source not found');
    const user = await this.prisma.user.findUnique({ where: { id: userId }, select: { displayName: true, providerDisplayName: true, email: true } });
    const policy: FieldPolicy = {
      subjectMode: source.subjectMode as FieldPolicy['subjectMode'],
      genericTitle: source.genericTitle,
      locationMode: source.locationMode as FieldPolicy['locationMode'],
      privateMode: source.privateMode as FieldPolicy['privateMode'],
    };
    return {
      user: { id: userId, displayName: user?.displayName ?? user?.providerDisplayName ?? user?.email ?? '' },
      credential: await this.describeCredential(userId, credential),
      source: {
        id: source.id,
        name: source.name,
        status: source.status as SourceStatus,
        window: computeWindow(source.pastDays, source.futureDays, now),
        policy,
      },
      server: { version: resolveApiVersion(__dirname), maxSnapshotEvents: MAX_SNAPSHOT_EVENTS, maxWindowDays: MAX_WINDOW_DAYS, snapshotVersion: SNAPSHOT_VERSION },
    };
  }

  /** The PAT's own expiry (read-only, scoped to the caller); `null` for any credential without one the server knows. */
  private async describeCredential(userId: string, credential: AuthCredentialInfo | null): Promise<ConnectorSessionDto['credential']> {
    if (credential?.kind === 'pat') {
      const pat = await this.prisma.personalAccessToken.findFirst({ where: { id: credential.tokenId, userId }, select: { expiresAt: true } });
      return { kind: 'personal_access_token', expiresAt: pat ? pat.expiresAt.toISOString() : null };
    }
    if (credential?.kind === 'oauth') return { kind: 'oauth', expiresAt: null };
    if (credential?.kind === 'node') return { kind: 'node', expiresAt: null };
    return { kind: 'session', expiresAt: null };
  }
}
