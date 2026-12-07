import { Injectable, Logger } from '@nestjs/common';
import { buildBearerChallenge, type AuthCredentialInfo } from '@marinoscar/platform-api/identity';
import { resolveApiVersion } from '@marinoscar/platform-api/host';
import { z } from 'zod';

import { MCP_OAUTH_RESOURCE_ID } from './mcp.oauth';
import { META, SUPPORTED_VERSIONS, negotiateInitialize, type McpRequestContext, type RpcMessage } from './mcp.protocol';
import { RPC, errorResult, forRevision, rpcError, rpcResult, type McpToolResult, type RpcId, type RpcResponse } from './mcp.results';
import { MCP_INSTRUCTIONS, MCP_TOOLS, toolAnnotations, type McpTool, type McpToolContext } from './mcp.tools';

/** A REST answer of 4xx/5xx inside a tool. Its message is Syncora's own error text (never event content). */
export class McpApiError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

/** One in-process REST call as the MCP caller (the controller binds it to `InProcessDelegation`). */
export type McpCaller = (options: { method: 'GET' | 'POST'; url: string; payload?: unknown; headers?: Record<string, string> }) => Promise<{
  statusCode: number;
  body: string;
}>;

export interface DispatchOutcome {
  status: number;
  body: RpcResponse;
  headers?: Record<string, string>;
}

/** The server's identity; `version` is the API's own version. */
export function serverInfo(): { name: string; title: string; version: string } {
  return { name: 'syncora', title: 'Syncora', version: resolveApiVersion(__dirname) };
}

/**
 * An OAuth token is limited to the scopes the user ticked; a personal access
 * token or a session gets every tool. (Permissions are enforced again by the
 * REST route the tool calls: a token's permissions are narrowed to its scopes.)
 */
export function scopeAllowed(tool: Pick<McpTool, 'scope'>, credential: AuthCredentialInfo | null): boolean {
  if (credential?.kind !== 'oauth') return true;
  return credential.scopes.includes(tool.scope);
}

/** The scopes a step-up asks for: what the token holds plus what is missing. */
export function stepUpChallenge(credential: AuthCredentialInfo | null, missing: readonly string[]): string {
  const held = credential?.kind === 'oauth' ? credential.scopes : [];
  return buildBearerChallenge({
    resourceId: MCP_OAUTH_RESOURCE_ID,
    error: 'insufficient_scope',
    errorDescription: 'This tool needs more permission than the user allowed',
    scope: [...new Set([...held, ...missing])],
  });
}

/** The tool a `tools/call` names when the token's scopes do not cover it, else `null`. */
export function missingScope(msg: RpcMessage, credential: AuthCredentialInfo | null): string | null {
  if (msg.method !== 'tools/call') return null;
  const name = (msg.params as { name?: unknown } | undefined)?.name;
  const tool = MCP_TOOLS.find((t) => t.name === name);
  if (!tool || scopeAllowed(tool, credential)) return null;
  return tool.scope;
}

/** One `tools/list` entry for a revision (`title` and `outputSchema` arrived in 2025-06-18). */
export function toolListEntry(tool: McpTool, withTitle: boolean): Record<string, unknown> {
  const inputSchema = z.toJSONSchema(tool.input, { target: 'draft-2020-12' }) as Record<string, unknown>;
  delete inputSchema.$schema;
  return {
    name: tool.name,
    ...(withTitle ? { title: tool.title } : {}),
    description: tool.description,
    inputSchema,
    annotations: toolAnnotations(tool),
  };
}

/** Routes one JSON-RPC message. HTTP stays in the controller. */
@Injectable()
export class McpDispatcher {
  private readonly log = new Logger('McpDispatcher');

  async dispatch(msg: RpcMessage, rctx: McpRequestContext, caller: McpCaller): Promise<DispatchOutcome | null> {
    const id = msg.id as RpcId | undefined;
    if (id === undefined) return null; // a notification: nothing to answer
    const method = String(msg.method);
    const { flags } = rctx;
    const ok = (result: Record<string, unknown>): DispatchOutcome => ({ status: 200, body: rpcResult(id, this.decorate(result, rctx)) });
    const notFound = (message: string): DispatchOutcome => ({ status: flags.perRequestMeta ? 404 : 200, body: rpcError(id, RPC.METHOD_NOT_FOUND, message) });

    switch (method) {
      case 'initialize':
        if (!flags.handshake) return notFound(`initialize is not part of protocol ${rctx.version}: call server/discover. Supported: ${SUPPORTED_VERSIONS.join(', ')}`);
        return ok({
          protocolVersion: negotiateInitialize((msg.params as { protocolVersion?: unknown } | undefined)?.protocolVersion),
          capabilities: { tools: { listChanged: false } },
          serverInfo: serverInfo(),
          instructions: MCP_INSTRUCTIONS,
        });
      case 'ping':
        if (!flags.handshake) return notFound('Method not found: ping (removed in 2026-07-28)');
        return ok({});
      case 'server/discover':
        return ok({ supportedVersions: [...SUPPORTED_VERSIONS], capabilities: { tools: { listChanged: false } }, instructions: MCP_INSTRUCTIONS });
      case 'tools/list':
        // Deterministic order: the registry's. An OAuth app sees only what its consent covers.
        return ok({ tools: MCP_TOOLS.filter((t) => scopeAllowed(t, rctx.credential)).map((t) => toolListEntry(t, flags.toolTitle)) });
      case 'tools/call':
        return this.toolsCall(msg, id, rctx, caller, ok);
      default:
        // Resources, prompts, sampling, elicitation and the rest are not offered on any revision.
        return notFound(`Method not found: ${method.slice(0, 100)}`);
    }
  }

  private async toolsCall(
    msg: RpcMessage,
    id: RpcId,
    rctx: McpRequestContext,
    caller: McpCaller,
    ok: (result: Record<string, unknown>) => DispatchOutcome,
  ): Promise<DispatchOutcome> {
    const params = (msg.params ?? {}) as { name?: unknown; arguments?: unknown };
    const name = String(params.name ?? '');
    const tool = MCP_TOOLS.find((t) => t.name === name);
    if (!tool) return { status: 200, body: rpcError(id, RPC.INVALID_PARAMS, `Unknown tool ${name.slice(0, 64)}`) };
    const finish = (r: McpToolResult) => ok({ ...forRevision(r, rctx.flags.structuredContent) });
    if (!scopeAllowed(tool, rctx.credential)) return finish(errorResult(`${tool.name} needs the ${tool.scope} permission: reconnect the app and allow it.`));
    const args = tool.input.safeParse(params.arguments ?? {});
    if (!args.success) return finish(errorResult(`Invalid arguments: ${args.error.issues.map((i) => `${i.path.join('.')}: ${i.message}`).join('; ')}`));
    try {
      return finish(await tool.call(args.data as Record<string, unknown>, this.context(caller)));
    } catch (e) {
      if (e instanceof McpApiError) {
        this.log.warn(`mcp tool ${tool.name} failed: ${e.status} ${e.code}`);
        if (e.status === 401 && rctx.credential?.kind === 'oauth') return tokenRevoked(id);
        return finish(errorResult(`${tool.name} failed (${e.status} ${e.code}): ${e.message}`));
      }
      this.log.error(`mcp tool ${tool.name} threw: ${e instanceof Error ? e.constructor.name : 'error'}`);
      return finish(errorResult(`${tool.name} failed with an internal error; try again later.`));
    }
  }

  /** REST in-process as the caller; the `{ data }` envelope is unwrapped, an error answer throws. */
  private context(caller: McpCaller): McpToolContext {
    return {
      api: async <T>(method: 'GET' | 'POST', path: string, body?: unknown): Promise<T> => {
        const res = await caller({ method, url: path, ...(body !== undefined ? { payload: body as object } : {}), headers: { accept: 'application/json' } });
        let parsed: unknown = undefined;
        try {
          parsed = res.body ? JSON.parse(res.body) : undefined;
        } catch {
          parsed = undefined;
        }
        if (res.statusCode >= 400) {
          const err = (parsed ?? {}) as { code?: unknown; message?: unknown; error?: unknown };
          const message = typeof err.message === 'string' ? err.message : Array.isArray(err.message) ? err.message.join('; ') : 'request failed';
          throw new McpApiError(res.statusCode, typeof err.code === 'string' ? err.code : typeof err.error === 'string' ? err.error : 'ERROR', message.slice(0, 300));
        }
        if (parsed !== null && typeof parsed === 'object' && 'data' in (parsed as object)) return (parsed as { data: T }).data;
        return parsed as T;
      },
    };
  }

  /** 2026-07-28 result fields: `resultType` and the server's identity in `_meta`. */
  private decorate(result: Record<string, unknown>, rctx: McpRequestContext): Record<string, unknown> {
    if (!rctx.flags.perRequestMeta) return result;
    return { ...result, resultType: 'complete', _meta: { [META.serverInfo]: serverInfo() } };
  }
}

/** An OAuth token that stopped being valid during a call: HTTP 401 with the platform's challenge, so the client signs in again. */
export function tokenRevoked(id: RpcId): DispatchOutcome {
  let challenge: string | undefined;
  try {
    challenge = buildBearerChallenge({ resourceId: MCP_OAUTH_RESOURCE_ID, error: 'invalid_token', errorDescription: 'The access token is invalid or expired' });
  } catch {
    // No APP_URL: the 401 stands without the header.
  }
  return { status: 401, body: rpcError(id, RPC.INVALID_REQUEST, 'Unauthorized: the access token is no longer valid; sign in again'), ...(challenge ? { headers: { 'www-authenticate': challenge } } : {}) };
}
