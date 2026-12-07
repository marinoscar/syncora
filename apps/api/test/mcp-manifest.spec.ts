// Pins every MCP tool's name, scope, effect, hints and schema hash. A tool name
// is permanent: never rename or remove one. A deliberate change regenerates the
// snapshot: UPDATE_MCP_MANIFEST=1 npx jest --config ./test/jest.config.js mcp-manifest
import { createHash } from 'node:crypto';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

import { missingScope, scopeAllowed, toolListEntry } from '../src/mcp/mcp.dispatcher';
import { MCP_SCOPE_CALENDAR_READ, MCP_SCOPE_SYNC_WRITE } from '../src/mcp/mcp.oauth';
import { MCP_TOOLS } from '../src/mcp/mcp.tools';

const SNAPSHOT = join(__dirname, '__snapshots__', 'mcp-tools.json');

function manifest() {
  return MCP_TOOLS.map((tool) => {
    const entry = toolListEntry(tool, true);
    return {
      name: tool.name,
      title: tool.title,
      scope: tool.scope,
      effect: tool.effect,
      openWorld: tool.openWorld,
      annotations: entry.annotations,
      inputSchemaSha256: createHash('sha256').update(JSON.stringify(entry.inputSchema)).digest('hex'),
    };
  });
}

describe('MCP tool manifest', () => {
  it('matches the pinned snapshot', () => {
    const current = manifest();
    if (process.env.UPDATE_MCP_MANIFEST === '1' || !existsSync(SNAPSHOT)) {
      writeFileSync(SNAPSHOT, `${JSON.stringify(current, null, 2)}\n`);
    }
    const pinned = JSON.parse(readFileSync(SNAPSHOT, 'utf8')) as { name: string }[];
    // A removed or renamed tool fails here even when the snapshot is regenerated.
    for (const { name } of pinned) expect(current.map((t) => t.name)).toContain(name);
    expect(current).toEqual(pinned);
  });

  it('every tool declares a valid name, title, scope, effect and openWorld', () => {
    const names = new Set<string>();
    for (const tool of MCP_TOOLS) {
      expect(tool.name).toMatch(/^[a-z][a-z0-9_]{0,63}$/);
      expect(names.has(tool.name)).toBe(false);
      names.add(tool.name);
      expect(tool.title.length).toBeGreaterThan(0);
      expect([MCP_SCOPE_CALENDAR_READ, MCP_SCOPE_SYNC_WRITE]).toContain(tool.scope);
      expect(['read', 'write', 'destructive']).toContain(tool.effect);
      expect(typeof tool.openWorld).toBe('boolean');
      // A read tool is offered by the read scope; anything that changes state needs the write scope.
      expect(tool.scope === MCP_SCOPE_SYNC_WRITE).toBe(tool.effect !== 'read');
    }
  });
});

describe('MCP scope gate', () => {
  const oauth = (scopes: string[]) => ({ kind: 'oauth' as const, tokenId: 't', grantId: 'g', clientId: 'c', resourceId: 'mcp', scopes });
  const writeTool = MCP_TOOLS.find((t) => t.name === 'sync_run_now')!;
  const readTool = MCP_TOOLS.find((t) => t.name === 'sync_status')!;

  it('gives a personal access token or a session every tool', () => {
    expect(scopeAllowed(writeTool, { kind: 'pat', tokenId: 'p' })).toBe(true);
    expect(scopeAllowed(writeTool, { kind: 'jwt' })).toBe(true);
  });

  it('limits an OAuth app to its scopes and names the missing one for a step-up', () => {
    const token = oauth([MCP_SCOPE_CALENDAR_READ]);
    expect(scopeAllowed(readTool, token)).toBe(true);
    expect(scopeAllowed(writeTool, token)).toBe(false);
    expect(missingScope({ method: 'tools/call', params: { name: 'sync_run_now' } }, token)).toBe(MCP_SCOPE_SYNC_WRITE);
    expect(missingScope({ method: 'tools/call', params: { name: 'sync_status' } }, token)).toBeNull();
    expect(missingScope({ method: 'tools/list' }, token)).toBeNull();
  });
});
