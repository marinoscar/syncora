import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { MemoryRouter } from 'react-router-dom';
import { PlatformHostProvider } from '@marinoscar/platform-web/core';
import { createTestPlatformHost } from '@marinoscar/platform-web/testing';
import type { GoogleConnectionDto } from '@syncora/contract';

import { GooglePage } from '../pages/GooglePage';

const connected: GoogleConnectionDto = {
  connected: true,
  status: 'connected',
  accountEmail: 'person-a@example.test',
  scopes: [],
  connectedAt: '2026-12-01T10:00:00.000Z',
  lastErrorCode: null,
  configured: true,
};

function renderPage(host: ReturnType<typeof createTestPlatformHost>, url = '/google') {
  return render(
    <MemoryRouter initialEntries={[url]}>
      <PlatformHostProvider host={host}>
        <GooglePage />
      </PlatformHostProvider>
    </MemoryRouter>,
  );
}

describe('GooglePage', () => {
  it('shows the connected account and the callback result', async () => {
    const host = createTestPlatformHost({ permissions: ['calendar:read', 'calendar:write'], responses: { 'GET /google': connected } });
    renderPage(host, '/google?status=connected');
    expect(await screen.findByText('person-a@example.test')).toBeInTheDocument();
    expect(screen.getByText('Google Calendar is connected.')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Reconnect' })).toBeEnabled();
  });

  it('explains a denied consent', async () => {
    const host = createTestPlatformHost({ permissions: ['calendar:read'], responses: { 'GET /google': { ...connected, connected: false, status: 'disconnected', accountEmail: null } } });
    renderPage(host, '/google?status=denied');
    expect(await screen.findByText(/Google access was not granted/)).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Connect Google Calendar' })).not.toBeInTheDocument();
  });

  it('warns when the deployment has no Google OAuth client', async () => {
    const host = createTestPlatformHost({
      permissions: ['calendar:read', 'calendar:write'],
      responses: { 'GET /google': { ...connected, connected: false, status: 'disconnected', accountEmail: null, configured: false } },
    });
    renderPage(host);
    expect(await screen.findByText(/no Google OAuth client configured/)).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Connect Google Calendar' })).toBeDisabled();
  });

  it('disconnects after confirmation', async () => {
    let current: GoogleConnectionDto = connected;
    const host = createTestPlatformHost({
      permissions: ['calendar:read', 'calendar:write'],
      responses: {
        'GET /google': () => current,
        'POST /google/disconnect': () => {
          current = { ...connected, connected: false, status: 'disconnected', accountEmail: null };
          return undefined;
        },
      },
    });
    renderPage(host);
    fireEvent.click(await screen.findByRole('button', { name: 'Disconnect' }));
    const dialog = await screen.findByRole('dialog');
    fireEvent.click(within(dialog).getByRole('button', { name: 'Disconnect' }));
    await waitFor(() => expect(screen.getByText('Not connected')).toBeInTheDocument());
    expect(host.requests.some((r) => r.method === 'POST' && r.path === '/google/disconnect')).toBe(true);
  });
});
