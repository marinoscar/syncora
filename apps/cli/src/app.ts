import { readFileSync } from 'node:fs';

import { APP_NAME, CLI_NAME, REPO_SLUG } from '@app/shared';
import type { CreateCliOptions } from '@marinoscar/platform-cli';

import { calendarCommands } from './calendar.command.js';
import { mcpCommand } from './mcp.command.js';

/** This CLI's version: apps/cli/package.json, or `0.0.0-unknown` in an unusual install. */
function readVersion(): string {
  try {
    const manifest = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')) as { version?: string };
    return manifest.version || '0.0.0-unknown';
  } catch {
    return '0.0.0-unknown';
  }
}

/**
 * The CLI is `@marinoscar/platform-cli`, composed with this app's identity
 * (packages/shared/identity.json): the binary name seeds `~/.<name>/` and the
 * `<NAME>_` environment prefix. Add app commands through `extraCommands`.
 */
export const APP_CLI_OPTIONS: CreateCliOptions = {
  identity: { name: CLI_NAME, displayName: `${APP_NAME} CLI`, productName: APP_NAME, repoSlug: REPO_SLUG },
  version: readVersion(),
  // Syncora's commands (sources, snapshot, runs, google, sync, events, status) and the MCP bridge.
  extraCommands: [calendarCommands, mcpCommand],
  // The shared host proxy of a VPS: give the MCP endpoint its own timeout (infra/nginx/app.d/locations/mcp.conf).
  proxy: { streamPaths: [{ path: '/api/mcp', timeoutSeconds: 120 }] },
};
