import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

import { CLI_NAME } from '@app/shared';
import { configDirName, configFileName, envVar } from '@marinoscar/platform-cli';
import { ApiClient, AuthRequiredError, resolveApiBaseUrl, type FetchLike } from '@marinoscar/platform-cli/api-client';

/**
 * The Syncora API as the logged-in user, for this app's commands. Same
 * precedence as the built-in `api` command: `SYNCORA_SERVER_URL` /
 * `SYNCORA_TOKEN` (a personal access token on a connector machine), then what
 * `syncora login` stored. The token stays inside the client; nothing here
 * prints it.
 *
 * WORKAROUND for a missing platform seam: the platform resolves credentials
 * with `requireCredentials`, which no public subpath exports yet (the same
 * workaround as Hexactra's console CLI).
 */
let factory: (() => ApiClient) | null = null;

/** Tests swap the client (a fake `fetch`, no real login). */
export function setSyncoraApiFactory(next: (() => ApiClient) | null): void {
  factory = next;
}

interface Stored {
  serverUrl?: string;
  token?: string;
}

function stored(): Stored {
  try {
    return JSON.parse(readFileSync(join(homedir(), configDirName(), configFileName()), 'utf8')) as Stored;
  } catch {
    return {};
  }
}

/** The API root and token (the MCP stdio bridge forwards raw JSON-RPC with them). Never print the token. */
export function syncoraCredentials(): { apiBaseUrl: string; token: string } {
  const file = stored();
  const serverUrl = process.env[envVar('SERVER_URL')] || file.serverUrl;
  const token = process.env[envVar('TOKEN')] || file.token;
  if (!serverUrl || !token) {
    throw new AuthRequiredError(`Not logged in. Run \`${CLI_NAME} login\` first, or set ${envVar('SERVER_URL')} and ${envVar('TOKEN')}.`);
  }
  return { apiBaseUrl: resolveApiBaseUrl(serverUrl), token };
}

export function syncoraApi(fetch?: FetchLike): ApiClient {
  if (factory) return factory();
  const { apiBaseUrl, token } = syncoraCredentials();
  return new ApiClient({ baseUrl: apiBaseUrl, token, ...(fetch ? { fetch } : {}) });
}
