import { Body, Controller, Get, HttpCode, Post, Req, Res } from '@nestjs/common';
import { ApiTags } from '@nestjs/swagger';
import { Auth, InProcessDelegation, authCredentialOf, type RequestWithAuthCredential } from '@marinoscar/platform-api/identity';
import { SystemSettingsService } from '@marinoscar/platform-api/settings';
import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';

import { McpDispatcher, missingScope, stepUpChallenge, type McpCaller } from './mcp.dispatcher';
import { MCP_PATH } from './mcp.path';
import { MCP_VERSIONS, McpProtocolError, acceptsJson, isAllowedOrigin, requestContext, resolveVersion, type McpHeaders, type RpcMessage } from './mcp.protocol';
import { RPC, rpcError, type RpcId, type RpcResponse } from './mcp.results';

const CORS_ALLOW_HEADERS = 'authorization, content-type, mcp-protocol-version, mcp-method, mcp-name';

function isMcpPath(url: string): boolean {
  return url.split('?')[0]!.replace(/\/+$/, '') === MCP_PATH;
}

function header(req: FastifyRequest, name: string): string | undefined {
  const v = req.headers[name];
  return Array.isArray(v) ? v[0] : v;
}

function sendRpc(reply: FastifyReply, status: number, body: RpcResponse | RpcResponse[], headers: Record<string, string> = {}): FastifyReply {
  for (const [k, v] of Object.entries(headers)) reply.header(k, v);
  return reply.code(status).header('content-type', 'application/json').send(JSON.stringify(body));
}

/**
 * The transport rules that hold before authentication, as Fastify hooks on
 * `/api/mcp` only: a browser `Origin` that is not Syncora's own or loopback is
 * refused (DNS rebinding); `OPTIONS` is the CORS preflight; any method but
 * `POST` is `405`; an `Accept` without JSON is `406`; a body Fastify could not
 * parse becomes a JSON-RPC parse error. Called by `createApp`.
 */
export function registerMcpTransport(fastify: Pick<FastifyInstance, 'addHook'>, appUrl: string | undefined): void {
  fastify.addHook('onRequest', async (req, reply) => {
    if (!isMcpPath(req.url)) return;
    const origin = header(req, 'origin');
    if (origin !== undefined) {
      if (!isAllowedOrigin(origin, appUrl)) return sendRpc(reply, 403, rpcError(null, RPC.INVALID_REQUEST, `Origin ${origin.slice(0, 200)} is not allowed to call the MCP endpoint`));
      reply.header('access-control-allow-origin', origin).header('vary', 'Origin').header('access-control-expose-headers', 'www-authenticate');
    }
    if (req.method === 'OPTIONS') {
      return reply
        .code(204)
        .header('allow', 'POST, OPTIONS')
        .header('access-control-allow-methods', 'POST, OPTIONS')
        .header('access-control-allow-headers', CORS_ALLOW_HEADERS)
        .header('access-control-max-age', '86400')
        .send();
    }
    if (req.method !== 'POST') {
      reply.header('allow', 'POST');
      return sendRpc(reply, 405, rpcError(null, RPC.INVALID_REQUEST, `Method ${req.method} not allowed: the MCP endpoint accepts POST only (stateless, no sessions)`));
    }
    if (!acceptsJson(header(req, 'accept'))) return sendRpc(reply, 406, rpcError(null, RPC.INVALID_REQUEST, 'Not acceptable: this endpoint answers application/json only'));
    return;
  });

  fastify.addHook('onSend', async (req, reply, payload) => {
    if (!isMcpPath(req.url) || req.method !== 'POST') return payload;
    const status = reply.statusCode;
    if (status !== 400 && status !== 413 && status !== 415) return payload;
    if (typeof payload === 'string' && payload.includes('"jsonrpc"')) return payload; // our own answer
    reply.header('content-type', 'application/json');
    if (status === 413) return JSON.stringify(rpcError(null, RPC.INVALID_REQUEST, 'Request body too large'));
    if (status === 415) return JSON.stringify(rpcError(null, RPC.INVALID_REQUEST, 'Unsupported media type: send application/json'));
    return JSON.stringify(rpcError(null, RPC.PARSE_ERROR, 'Parse error'));
  });
}

function idOf(msg: RpcMessage): RpcId | undefined {
  const id = msg.id;
  if (id === undefined) return undefined;
  return typeof id === 'string' || typeof id === 'number' || id === null ? id : undefined;
}

/** `-32600` for a message that is not a JSON-RPC 2.0 request or notification; `null` when it is one. */
function invalid(msg: unknown): RpcResponse | null {
  if (msg === null || typeof msg !== 'object' || Array.isArray(msg)) return rpcError(null, RPC.INVALID_REQUEST, 'Invalid Request: a JSON-RPC message is an object');
  const m = msg as RpcMessage;
  const id = idOf(m) ?? null;
  if (m.jsonrpc !== '2.0') return rpcError(id, RPC.INVALID_REQUEST, 'Invalid Request: jsonrpc must be "2.0"');
  if (m.id !== undefined && idOf(m) === undefined) return rpcError(null, RPC.INVALID_REQUEST, 'Invalid Request: id must be a string, a number or null');
  if (typeof m.method !== 'string' || m.method === '') return rpcError(id, RPC.INVALID_REQUEST, 'Invalid Request: method is required');
  if (m.params !== undefined && (m.params === null || typeof m.params !== 'object' || Array.isArray(m.params))) return rpcError(id, RPC.INVALID_REQUEST, 'Invalid Request: params must be an object');
  return null;
}

/**
 * `POST /api/mcp`: the Model Context Protocol over Streamable HTTP
 * (stateless, one JSON response per request), revisions 2024-11-05 to
 * 2026-07-28. Authenticated like the rest of the API: a session, a personal
 * access token, or an OAuth `oat_` token for this protected resource (a
 * missing or bad credential is a 401 with the platform's challenge). Off until
 * an administrator turns it on (`syncora.mcpEnabled`, VISION §9). Every tool
 * calls the REST routes in-process as the caller (`InProcessDelegation`).
 */
@ApiTags('MCP')
@Controller('mcp')
export class McpController {
  constructor(
    private readonly dispatcher: McpDispatcher,
    private readonly delegation: InProcessDelegation,
    private readonly settings: SystemSettingsService,
  ) {}

  @Post()
  @HttpCode(200)
  @Auth()
  async post(@Req() req: FastifyRequest, @Body() body: unknown, @Res() res: FastifyReply): Promise<void> {
    if (!(await this.settings.getNamespace('syncora')).mcpEnabled) {
      return void (await sendRpc(res, 503, rpcError(null, RPC.DISABLED, 'The MCP server is turned off. An administrator turns it on in Administration → Syncora.')));
    }
    const caller: McpCaller = async (options) => {
      const out = await this.delegation.inject(req, { method: options.method, url: options.url, ...(options.payload !== undefined ? { payload: options.payload as object } : {}), headers: options.headers });
      return { statusCode: out.statusCode, body: out.body };
    };
    const credential = authCredentialOf(req as FastifyRequest & RequestWithAuthCredential);
    const headers: McpHeaders = { protocolVersion: header(req, 'mcp-protocol-version'), method: header(req, 'mcp-method'), name: header(req, 'mcp-name') };

    // A tools/call the token's scopes do not cover: 403 insufficient_scope for the whole request, so the client asks the user to allow it.
    const stepUp = (messages: readonly unknown[]): boolean => {
      const missing = [...new Set(messages.map((m) => missingScope(m as RpcMessage, credential)).filter((s): s is string => s !== null))];
      if (missing.length === 0) return false;
      void res
        .code(403)
        .header('www-authenticate', stepUpChallenge(credential, missing))
        .header('content-type', 'application/json')
        .header('cache-control', 'no-store')
        .send(JSON.stringify({ error: 'insufficient_scope', error_description: `This tool needs permission the user has not given this app yet (${missing.join(' ')}).` }));
      return true;
    };

    if (Array.isArray(body)) {
      // Batches exist in 2025-03-26 only (a request with no version header is 2025-03-26).
      let version;
      try {
        version = resolveVersion({ protocolVersion: headers.protocolVersion }, {});
      } catch (e) {
        if (e instanceof McpProtocolError) return void (await sendRpc(res, e.httpStatus, rpcError(null, e.code, e.message, e.data)));
        throw e;
      }
      if (!MCP_VERSIONS[version].batching) return void (await sendRpc(res, 400, rpcError(null, RPC.INVALID_REQUEST, `Invalid Request: JSON-RPC batches are not part of protocol ${version}`)));
      if (body.length === 0) return void (await sendRpc(res, 400, rpcError(null, RPC.INVALID_REQUEST, 'Invalid Request: an empty batch')));
      if (stepUp(body.filter((m) => invalid(m) === null))) return;
      const out: RpcResponse[] = [];
      for (const m of body) {
        const bad = invalid(m);
        if (bad) {
          out.push(bad);
          continue;
        }
        const msg = m as RpcMessage;
        try {
          const r = await this.dispatcher.dispatch(msg, requestContext({ protocolVersion: headers.protocolVersion }, msg, credential), caller);
          if (r?.status === 401) return void (await sendRpc(res, 401, r.body, r.headers));
          if (r) out.push(r.body);
        } catch (e) {
          if (!(e instanceof McpProtocolError)) throw e;
          if (msg.id !== undefined) out.push(rpcError(idOf(msg) ?? null, e.code, e.message, e.data));
        }
      }
      if (out.length === 0) return void (await res.status(202).send());
      return void (await sendRpc(res, 200, out));
    }

    const bad = invalid(body);
    if (bad) return void (await sendRpc(res, 400, bad));
    const msg = body as RpcMessage;
    let rctx;
    try {
      rctx = requestContext(headers, msg, credential);
    } catch (e) {
      if (e instanceof McpProtocolError) return void (await sendRpc(res, e.httpStatus, rpcError(idOf(msg) ?? null, e.code, e.message, e.data)));
      throw e;
    }
    if (stepUp([msg])) return;
    const out = await this.dispatcher.dispatch(msg, rctx, caller);
    if (out === null) return void (await res.status(202).send());
    await sendRpc(res, out.status, out.body, out.headers);
  }

  /** No server-initiated stream (stateless server); the transport hook answers first. */
  @Get()
  @Auth()
  get(@Res() res: FastifyReply): void {
    void res.status(405).header('allow', 'POST').send();
  }
}
