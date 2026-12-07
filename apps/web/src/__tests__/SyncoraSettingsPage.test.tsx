import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { PlatformHostProvider } from '@marinoscar/platform-web/core';
import { createTestPlatformHost } from '@marinoscar/platform-web/testing';

import { SyncoraSettingsPage } from '../pages/SyncoraSettingsPage';

const document = { version: 3, syncora: { mcpEnabled: false, pushPaused: false } };

function renderPage(host: ReturnType<typeof createTestPlatformHost>) {
  return render(
    <PlatformHostProvider host={host}>
      <SyncoraSettingsPage />
    </PlatformHostProvider>,
  );
}

describe('SyncoraSettingsPage', () => {
  it('turns the MCP server on with the loaded version', async () => {
    const host = createTestPlatformHost({
      permissions: ['system_settings:read', 'system_settings:write'],
      responses: {
        'GET /system-settings': document,
        'PATCH /system-settings': (request: { body?: unknown }) => ({ ...document, ...(request.body as object), version: 4 }),
      },
    });
    renderPage(host);
    const mcp = await screen.findByRole('switch', { name: 'MCP server enabled' });
    expect(mcp).not.toBeChecked();
    expect(screen.getByText('/api/mcp')).toBeInTheDocument();
    fireEvent.click(mcp);
    await waitFor(() => expect(screen.getByRole('switch', { name: 'MCP server enabled' })).toBeChecked());
    const patch = host.requests.find((r) => r.method === 'PATCH');
    expect(patch?.body).toEqual({ syncora: { mcpEnabled: true, pushPaused: false } });
    expect(patch?.ifMatch).toBe('3');
  });

  it('disables the switches without system_settings:write', async () => {
    const host = createTestPlatformHost({ permissions: ['system_settings:read'], responses: { 'GET /system-settings': { ...document, syncora: { mcpEnabled: true, pushPaused: false } } } });
    renderPage(host);
    const mcp = await screen.findByRole('switch', { name: 'MCP server enabled' });
    expect(mcp).toBeChecked();
    expect(mcp).toBeDisabled();
    expect(screen.getByRole('switch', { name: 'Pause pushes to Google' })).toBeDisabled();
  });
});
