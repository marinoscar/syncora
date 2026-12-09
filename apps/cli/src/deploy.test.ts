// What `syncora deploy` builds on a VPS (#34): the stack-agent sidecar is the
// platform's published image, at the installed platform version, because this
// app has no apps/stack-agent to build it from.
import { existsSync, readFileSync } from 'node:fs';
import { createRequire } from 'node:module';

import { describe, expect, it } from 'vitest';

const overlayUrl = new URL('../../../infra/compose/app.vps.stack-agent-image.compose.yml', import.meta.url);

describe('the stack-agent image the VPS deploy runs', () => {
  it('is the platform image of the installed platform version', () => {
    const overlay = readFileSync(overlayUrl, 'utf8');
    const platform = createRequire(import.meta.url)('@marinoscar/platform-cli/package.json') as { version: string };
    expect(overlay).toContain(`image: ghcr.io/marinoscar/enterpriseappbase-stack-agent:${platform.version}\n`);
    expect(overlay).toContain('build: !reset null');
  });

  it('is needed: this app has no apps/stack-agent to build from', () => {
    expect(existsSync(new URL('../../stack-agent', import.meta.url))).toBe(false);
  });
});
