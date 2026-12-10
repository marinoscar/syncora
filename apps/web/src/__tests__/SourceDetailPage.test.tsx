import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { MemoryRouter, Route, Routes } from 'react-router-dom';
import { PlatformHostProvider } from '@marinoscar/platform-web/core';
import { createTestPlatformHost, type TestApiRequest } from '@marinoscar/platform-web/testing';
import type { EventDto, PushRunDto, SnapshotRunDto, SourceDto } from '@syncora/contract';
import { REPO_SLUG } from '@app/shared';

import { SourceDetailPage } from '../pages/SourceDetailPage';

const ID = '11111111-1111-4111-8111-111111111111';

const source: SourceDto = {
  id: ID,
  name: 'Work Outlook',
  kind: 'outlook_desktop',
  status: 'active',
  subjectMode: 'generic',
  genericTitle: 'Busy',
  locationMode: 'omit',
  privateMode: 'availability_only',
  pastDays: 7,
  futureDays: 60,
  pushIntervalMinutes: 30,
  staleAfterHours: 24,
  destinationCalendarId: null,
  destinationCalendarName: 'Syncora: Work Outlook',
  lastSnapshotAt: null,
  lastCompleteSnapshotAt: null,
  lastPushAt: null,
  lastPushStatus: null,
  eventCount: 1,
  stale: false,
  createdAt: '2026-12-01T00:00:00.000Z',
  updatedAt: '2026-12-01T00:00:00.000Z',
};

const event = {
  id: 'e1',
  sourceId: ID,
  start: '2026-12-08T15:00:00.000Z',
  end: '2026-12-08T16:00:00.000Z',
  allDay: false,
  timeZone: null,
  title: 'Busy',
  subject: null,
  location: 'Room 4',
  private: false,
  recurring: false,
  pushState: 'synced',
} as EventDto;

const snapshot = {
  id: 'sn1',
  sourceId: ID,
  status: 'rejected',
  complete: true,
  windowStart: '2026-12-01T00:00:00.000Z',
  windowEnd: '2027-01-31T00:00:00.000Z',
  received: 3,
  added: 0,
  updated: 0,
  deleted: 0,
  unchanged: 0,
  clientName: null,
  clientVersion: null,
  errorCode: 'WINDOW_MISMATCH',
  createdAt: '2026-12-06T10:00:00.000Z',
} as SnapshotRunDto;

const push = {
  id: 'p1',
  sourceId: ID,
  trigger: 'manual',
  status: 'failed',
  created: 0,
  updated: 0,
  deleted: 0,
  failed: 2,
  errorCode: 'GOOGLE_REVOKED',
  startedAt: '2026-12-06T10:05:00.000Z',
  finishedAt: '2026-12-06T10:05:10.000Z',
} as PushRunDto;

function responses(extra: Record<string, unknown> = {}) {
  return {
    [`GET /sources/${ID}`]: source,
    [`GET /sources/${ID}/window`]: { start: '2026-11-30T00:00:00.000Z', end: '2027-02-05T00:00:00.000Z' },
    'GET /events': [event],
    [`GET /sources/${ID}/snapshots`]: [snapshot],
    [`GET /sources/${ID}/pushes`]: [push],
    ...extra,
  };
}

function renderPage(host: ReturnType<typeof createTestPlatformHost>) {
  return render(
    <MemoryRouter initialEntries={[`/sources/${ID}`]}>
      <PlatformHostProvider host={host}>
        <Routes>
          <Route path="/sources/:id" element={<SourceDetailPage />} />
          <Route path="/sources" element={<p>Sources list</p>} />
        </Routes>
      </PlatformHostProvider>
    </MemoryRouter>,
  );
}

describe('SourceDetailPage', () => {
  it('shows the preview, the histories and the connector setup', async () => {
    const host = createTestPlatformHost({ permissions: ['calendar:read'], responses: responses() });
    renderPage(host);
    expect(await screen.findByRole('heading', { name: 'Work Outlook' })).toBeInTheDocument();
    const preview = await screen.findByRole('list', { name: 'Events preview' });
    expect(within(preview).getByText('Busy')).toBeInTheDocument();
    expect(within(preview).getByText(/Room 4/)).toBeInTheDocument();
    expect(screen.getByText('WINDOW_MISMATCH')).toBeInTheDocument();
    expect(screen.getByText('GOOGLE_REVOKED')).toBeInTheDocument();
    expect(screen.getByText(`${window.location.origin}/api`)).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Create a personal access token' })).toHaveAttribute('href', '/settings/tokens');
    fireEvent.click(screen.getByRole('tab', { name: 'CLI and API' }));
    expect(screen.getByText(`syncora snapshot push --source ${ID} snapshot.json`)).toBeInTheDocument();
    expect(screen.getByText(/Authorization: Bearer pat_\.\.\./)).toBeInTheDocument();
    expect(screen.getByText(/Idempotency-Key/)).toBeInTheDocument();
    // The events query names the source and an offset datetime window.
    const eventsRequest = host.requests.find((r) => r.path.startsWith('/events?'));
    const query = new URLSearchParams(eventsRequest!.path.split('?')[1]);
    expect(query.get('sourceId')).toBe(ID);
    expect(new Date(query.get('to')!).getTime() - new Date(query.get('from')!).getTime()).toBe(14 * 24 * 60 * 60 * 1000);
  });

  it('opens the Windows tab with the download, the filled-in install command and the guide', async () => {
    const host = createTestPlatformHost({ permissions: ['calendar:read'], responses: responses() });
    renderPage(host);
    const tab = await screen.findByRole('tab', { name: 'Windows' });
    expect(tab).toHaveAttribute('aria-selected', 'true');
    const panel = screen.getByRole('tabpanel');
    const command = `powershell -ExecutionPolicy Bypass -File .\\Install-SyncoraConnector.ps1 -ServerUrl ${window.location.origin} -SourceId ${ID}`;
    expect(within(panel).getByText(command)).toBeInTheDocument();
    expect(within(panel).getByRole('button', { name: 'Copy Install command (PowerShell, in the extracted folder)' })).toBeInTheDocument();
    expect(within(panel).getByRole('link', { name: /Download the Windows connector/ })).toHaveAttribute(
      'href',
      `https://github.com/${REPO_SLUG}/releases/latest`,
    );
    expect(within(panel).getByRole('link', { name: 'Windows connector guide' })).toHaveAttribute(
      'href',
      `https://github.com/${REPO_SLUG}/blob/main/connectors/windows/README.md`,
    );
    expect(within(panel).getByText(/syncora-connector-windows-<version>\.zip/)).toBeInTheDocument();
    // The CLI content is on its own tab.
    expect(screen.queryByText(`syncora snapshot push --source ${ID} snapshot.json`)).not.toBeInTheDocument();
  });

  it('copies the install command', async () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true });
    const host = createTestPlatformHost({ permissions: ['calendar:read'], responses: responses() });
    renderPage(host);
    fireEvent.click(await screen.findByRole('button', { name: 'Copy Install command (PowerShell, in the extracted folder)' }));
    expect(writeText).toHaveBeenCalledWith(
      `powershell -ExecutionPolicy Bypass -File .\\Install-SyncoraConnector.ps1 -ServerUrl ${window.location.origin} -SourceId ${ID}`,
    );
  });

  it('keeps the policy read-only and hides the actions for a reader', async () => {
    const host = createTestPlatformHost({ permissions: ['calendar:read'], responses: responses() });
    renderPage(host);
    expect(await screen.findByLabelText('Generic title')).toBeDisabled();
    expect(screen.queryByRole('button', { name: 'Save policy' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Sync now' })).not.toBeInTheDocument();
  });

  it('saves the policy with PATCH', async () => {
    const host = createTestPlatformHost({
      permissions: ['calendar:read', 'calendar:write'],
      responses: responses({ [`PATCH /sources/${ID}`]: (r: TestApiRequest) => ({ ...source, ...(r.body as object) }) }),
    });
    renderPage(host);
    const title = await screen.findByLabelText('Generic title');
    fireEvent.change(title, { target: { value: 'Unavailable' } });
    fireEvent.change(screen.getByLabelText('Future days'), { target: { value: '90' } });
    fireEvent.click(screen.getByRole('button', { name: 'Save policy' }));
    expect(await screen.findByText(/Policy saved/)).toBeInTheDocument();
    const patch = host.requests.find((r) => r.method === 'PATCH');
    expect(patch?.body).toMatchObject({ genericTitle: 'Unavailable', futureDays: 90, subjectMode: 'generic' });
  });

  it('refuses an out-of-range value before calling the API', async () => {
    const host = createTestPlatformHost({ permissions: ['calendar:read', 'calendar:write'], responses: responses() });
    renderPage(host);
    fireEvent.change(await screen.findByLabelText('Push interval (minutes)'), { target: { value: '5' } });
    fireEvent.click(screen.getByRole('button', { name: 'Save policy' }));
    expect(await screen.findByText(/pushIntervalMinutes/)).toBeInTheDocument();
    expect(host.requests.some((r) => r.method === 'PATCH')).toBe(false);
  });

  it('pauses the source', async () => {
    const host = createTestPlatformHost({
      permissions: ['calendar:read', 'calendar:write'],
      responses: responses({ [`PATCH /sources/${ID}`]: (r: TestApiRequest) => ({ ...source, ...(r.body as object) }) }),
    });
    renderPage(host);
    fireEvent.click(await screen.findByRole('button', { name: 'Pause' }));
    expect(await screen.findByRole('button', { name: 'Resume' })).toBeInTheDocument();
    expect(host.requests.find((r) => r.method === 'PATCH')?.body).toEqual({ status: 'paused' });
  });

  it('removes the synced events and the source, then returns to the list', async () => {
    const host = createTestPlatformHost({
      permissions: ['calendar:read', 'calendar:write'],
      responses: responses({ [`POST /sources/${ID}/remove-synced`]: { jobId: 'j1' } }),
    });
    renderPage(host);
    fireEvent.click(await screen.findByRole('button', { name: 'Remove synced events' }));
    const dialog = await screen.findByRole('dialog');
    fireEvent.click(within(dialog).getByLabelText('Also delete this source'));
    fireEvent.click(within(dialog).getByRole('button', { name: 'Remove' }));
    expect(await screen.findByText('Sources list')).toBeInTheDocument();
    await waitFor(() => expect(host.requests.some((r) => r.path === `/sources/${ID}/remove-synced?deleteSource=true`)).toBe(true));
  });
});
