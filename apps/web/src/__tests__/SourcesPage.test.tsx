import { render, screen } from '@testing-library/react';
import { MemoryRouter } from 'react-router-dom';
import { PlatformHostProvider } from '@marinoscar/platform-web/core';
import { createTestPlatformHost } from '@marinoscar/platform-web/testing';
import type { SourceDto } from '@syncora/contract';

import { SourcesPage } from '../pages/SourcesPage';

const source = {
  id: 's1',
  name: 'Work Outlook',
  eventCount: 12,
  stale: true,
} as SourceDto;

describe('SourcesPage', () => {
  it('lists the sources the API returns, with a stale badge', async () => {
    const host = createTestPlatformHost({ permissions: ['calendar:read', 'calendar:write'], responses: { 'GET /sources': [source] } });
    render(
      <MemoryRouter>
        <PlatformHostProvider host={host}>
          <SourcesPage />
        </PlatformHostProvider>
      </MemoryRouter>,
    );
    expect(await screen.findByText('Work Outlook')).toBeInTheDocument();
    expect(screen.getByText('Stale')).toBeInTheDocument();
    expect(screen.getByLabelText('New source name')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /Work Outlook/ })).toHaveAttribute('href', '/sources/s1');
  });

  it('hides the add form from a reader', async () => {
    const host = createTestPlatformHost({ permissions: ['calendar:read'], responses: { 'GET /sources': [] } });
    render(
      <MemoryRouter>
        <PlatformHostProvider host={host}>
          <SourcesPage />
        </PlatformHostProvider>
      </MemoryRouter>,
    );
    expect(await screen.findByText('No sources yet.')).toBeInTheDocument();
    expect(screen.queryByLabelText('New source name')).not.toBeInTheDocument();
  });
});
