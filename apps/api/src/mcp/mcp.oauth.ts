// Registers the MCP endpoint as an OAuth protected resource and its scopes,
// at import time, before bootstrap (src/platform/platform.ts imports this
// file). Hosted assistants (Claude, ChatGPT) sign in with OAuth and get only
// the scopes the owner ticks; a token's permissions are the owner's
// intersected with its scopes, and it is admitted only under `/api/mcp`.
// Personal access tokens and sessions keep every tool.
import { registerPlatformHostAppMetrics } from '@marinoscar/platform-api/host';
import { OAUTH_APP_METRICS, registerOAuthProtectedResource, registerOAuthScope } from '@marinoscar/platform-api/identity';

import { MCP_PATH } from './mcp.path';

// The OAuth server's four counters (authorizations, tokens issued, refusals, registrations).
registerPlatformHostAppMetrics(OAUTH_APP_METRICS);

/** The protected resource id of `/api/mcp`. */
export const MCP_OAUTH_RESOURCE_ID = 'mcp';

export const MCP_SCOPE_CALENDAR_READ = 'calendar:read';
export const MCP_SCOPE_SYNC_WRITE = 'sync:write';

registerOAuthScope({
  id: MCP_SCOPE_CALENDAR_READ,
  title: 'Read your synchronized calendar',
  description: 'See your synchronized events (only the fields your policy allows), free/busy time and sync status.',
  permissions: ['calendar:read'],
  risk: 'low',
  default: true,
});

registerOAuthScope({
  id: MCP_SCOPE_SYNC_WRITE,
  title: 'Run synchronization',
  description: 'Start a push of your synchronized events to Google Calendar.',
  permissions: ['calendar:read', 'calendar:write'],
  risk: 'elevated',
});

registerOAuthProtectedResource({
  id: MCP_OAUTH_RESOURCE_ID,
  path: MCP_PATH,
  routePrefixes: [MCP_PATH],
  scopes: [MCP_SCOPE_CALENDAR_READ, MCP_SCOPE_SYNC_WRITE],
  name: 'Syncora MCP',
});
