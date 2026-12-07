import { Module } from '@nestjs/common';

import { McpController } from './mcp.controller';
import { McpDispatcher } from './mcp.dispatcher';

/** Syncora as an MCP server (`POST /api/mcp`; docs/mcp.md). */
@Module({
  controllers: [McpController],
  providers: [McpDispatcher],
})
export class McpModule {}
