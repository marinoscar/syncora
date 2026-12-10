import { readFileSync } from 'node:fs';

import { Controller, Get, Header, Query } from '@nestjs/common';
import { ApiTags } from '@nestjs/swagger';
import { RawResponse } from '@marinoscar/platform-api/core';
import { AuthCredential, Auth, CurrentUser, Public, type AuthCredentialInfo } from '@marinoscar/platform-api/identity';

import { CALENDAR_WRITE } from './calendar.permissions';
import { ConnectorSessionQueryDto } from './calendar.dto';
import { ConnectorService } from './connector.service';

/** The published snapshot JSON Schema, read once from the contract package (it ships in its `schema/` folder). */
let schemaText: string | undefined;
function snapshotSchemaText(): string {
  schemaText ??= readFileSync(require.resolve('@syncora/contract/schema/snapshot.schema.json'), 'utf8');
  return schemaText;
}

/**
 * `/api/connector`: what a connector calls before it scans. Same credentials and
 * permission as snapshot submit (`calendar:write`; a session or a personal access token).
 */
@ApiTags('Connector')
@Controller('connector')
export class ConnectorController {
  constructor(private readonly connector: ConnectorService) {}

  @Get('session')
  @Auth({ permissions: [CALENDAR_WRITE] })
  session(@CurrentUser('id') userId: string, @Query() query: ConnectorSessionQueryDto, @AuthCredential() credential: AuthCredentialInfo | null) {
    return this.connector.session(userId, query.sourceId, credential);
  }

  /** The snapshot contract as a JSON Schema, for connectors that cannot import zod. */
  @Get('snapshot.schema.json')
  @Public()
  @RawResponse()
  @Header('Content-Type', 'application/schema+json; charset=utf-8')
  @Header('Cache-Control', 'public, max-age=300')
  snapshotSchema(): string {
    return snapshotSchemaText();
  }
}
