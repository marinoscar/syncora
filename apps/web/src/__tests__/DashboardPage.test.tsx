import { fireEvent, render, screen } from '@testing-library/react';
import { MemoryRouter } from 'react-router-dom';
import { PlatformHostProvider } from '@marinoscar/platform-web/core';
import { createTestPlatformHost } from '@marinoscar/platform-web/testing';
import type { GoogleConnectionDto, SourceDto, StatusDto } from '@syncora/contract';

import { DashboardPage } from '../pages/DashboardPage';

const google: GoogleConnectionDto = {
  connected: true,
  status: 'connected',
  accountEmail: 'person-a@example.test',
  scopes: [],
  connectedAt: '2026-12-01T10:00:00.000Z',
  lastErrorCode: null,
  configured: true,
};

const source = {
  id: 's1',
  name: 'Work Outlook',
  status: 'active',
  eventCount: 12,
  stale: true,
  lastSnapshotAt: '2026-12-06T10:00:00.000Z',
  lastPushAt: '2026-12-06T10:05:00.000Z',
  lastPushStatus: 'succeeded',
} as SourceDto;

const status = (overrides: Partial<StatusDto> = {}): StatusDto => ({
  google,
  sources: [source],
  totals: { sources: 1, activeSources: 1, staleSources: 1, events: 12, pendingPushes: 0 },
  ...overrides,
});

function renderPage(host: ReturnType<typeof createTestPlatformHost>) {
  return render(
    <MemoryRouter>
      <PlatformHostProvider host={host}>
        <DashboardPage />
      </PlatformHostProvider>
    </MemoryRouter>,
  );
}

describe('DashboardPage', () => {
  it('shows the Google connection, the totals and a card per source', async () => {
    const host = createTestPlatformHost({ permissions: ['calendar:read'], responses: { 'GET /status': status() } });
    renderPage(host);
    expect(await screen.findByRole('link', { name: 'Work Outlook' })).toHaveAttribute('href', '/sources/s1');
    expect(screen.getByText(/person-a@example\.test/)).toBeInTheDocument();
    expect(screen.getByText('Stale', { selector: '.MuiChip-label' })).toBeInTheDocument();
    expect(screen.getByText('12 events')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Manage' })).toHaveAttribute('href', '/google');
    // A reader cannot sync.
    expect(screen.queryByRole('button', { name: 'Sync now' })).not.toBeInTheDocument();
  });

  it('lets a writer sync a source now', async () => {
    const host = createTestPlatformHost({
      permissions: ['calendar:read', 'calendar:write'],
      responses: { 'GET /status': status(), 'POST /sources/s1/sync': { queued: true, reason: null, jobId: 'j1' } },
    });
    renderPage(host);
    fireEvent.click(await screen.findByRole('button', { name: 'Sync now' }));
    expect(await screen.findByText(/is queued/)).toBeInTheDocument();
    expect(host.requests.some((r) => r.method === 'POST' && r.path === '/sources/s1/sync')).toBe(true);
  });

  it('guides a new user to add a source and connect Google', async () => {
    const host = createTestPlatformHost({
      permissions: ['calendar:read'],
      responses: {
        'GET /status': status({
          google: { ...google, connected: false, status: 'disconnected', accountEmail: null },
          sources: [],
          totals: { sources: 0, activeSources: 0, staleSources: 0, events: 0, pendingPushes: 0 },
        }),
      },
    });
    renderPage(host);
    expect(await screen.findByText('Get started')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Add a calendar source' })).toHaveAttribute('href', '/sources');
    expect(screen.getByRole('link', { name: 'Connect Google Calendar' })).toHaveAttribute('href', '/google');
  });
});
