import { useCallback, useEffect, useState } from 'react';
import { Link as RouterLink } from 'react-router-dom';
import { Alert, Box, Button, Card, CardActions, CardContent, Chip, CircularProgress, Container, Link, Stack, Typography } from '@mui/material';
import { usePlatformHost } from '@marinoscar/platform-web/core';
import type { SourceDto, StatusDto } from '@syncora/contract';

import { errorText, formatDateTime, pushStatusColor } from './format';

const GOOGLE_STATUS_TEXT: Record<StatusDto['google']['status'], string> = {
  connected: 'Connected',
  revoked: 'Access revoked: reconnect',
  error: 'Error: reconnect',
  disconnected: 'Not connected',
};

/** The home page: the Google connection, totals and one card per source (`GET /api/status`). */
export function DashboardPage() {
  const { api, viewer } = usePlatformHost();
  const canRead = viewer.hasPermission('calendar:read');
  const canWrite = viewer.hasPermission('calendar:write');
  const [status, setStatus] = useState<StatusDto | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [message, setMessage] = useState<{ severity: 'success' | 'warning' | 'error'; text: string } | null>(null);
  const [syncing, setSyncing] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      setStatus(await api.get<StatusDto>('/status'));
      setError(null);
    } catch (e) {
      setError(errorText(e, 'Could not load the status'));
    }
  }, [api]);

  useEffect(() => {
    if (canRead) void load();
  }, [canRead, load]);

  const syncNow = async (source: SourceDto) => {
    setSyncing(source.id);
    try {
      const result = await api.post<{ queued: boolean; reason?: string | null }>(`/sources/${source.id}/sync`, {});
      setMessage(
        result.queued
          ? { severity: 'success', text: `A push of ${source.name} to Google is queued.` }
          : { severity: 'warning', text: 'Connect Google Calendar before syncing.' },
      );
      await load();
    } catch (e) {
      setMessage({ severity: 'error', text: errorText(e, 'Could not queue the sync') });
    } finally {
      setSyncing(null);
    }
  };

  if (!canRead) {
    return (
      <Container maxWidth="md" sx={{ py: 4 }}>
        <Typography variant="h4" component="h1">
          Welcome
        </Typography>
        <Typography color="text.secondary" sx={{ mt: 1 }}>
          Your account cannot read calendars yet. Ask an administrator for access.
        </Typography>
      </Container>
    );
  }

  const google = status?.google;
  const totals = status?.totals;

  return (
    <Container maxWidth="lg" sx={{ py: { xs: 2, sm: 4 } }}>
      <Typography variant="h4" component="h1" gutterBottom>
        Dashboard
      </Typography>
      {error && (
        <Alert severity="error" sx={{ mb: 2 }}>
          {error}
        </Alert>
      )}
      {message && (
        <Alert severity={message.severity} onClose={() => setMessage(null)} sx={{ mb: 2 }}>
          {message.text}
        </Alert>
      )}
      {!status && !error && (
        <Box sx={{ display: 'grid', placeItems: 'center', py: 6 }}>
          <CircularProgress aria-label="Loading" />
        </Box>
      )}
      {status && google && totals && (
        <Stack spacing={3}>
          <Card variant="outlined">
            <CardContent>
              <Stack direction={{ xs: 'column', sm: 'row' }} spacing={1} sx={{ alignItems: { sm: 'center' }, justifyContent: 'space-between' }}>
                <Box>
                  <Typography variant="h6" component="h2">
                    Google Calendar
                  </Typography>
                  <Typography color="text.secondary" sx={{ wordBreak: 'break-word' }}>
                    {GOOGLE_STATUS_TEXT[google.status]}
                    {google.connected && google.accountEmail ? ` as ${google.accountEmail}` : ''}
                  </Typography>
                </Box>
                <Stack direction="row" spacing={1} sx={{ alignItems: 'center' }}>
                  <Chip label={google.connected ? 'Connected' : 'Not connected'} color={google.connected ? 'success' : 'warning'} size="small" />
                  <Button component={RouterLink} to="/google" size="small">
                    {google.connected ? 'Manage' : 'Connect Google'}
                  </Button>
                </Stack>
              </Stack>
            </CardContent>
          </Card>

          <Box
            aria-label="Totals"
            sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: 'repeat(2, minmax(0, 1fr))', sm: 'repeat(5, minmax(0, 1fr))' } }}
          >
            <Total label="Sources" value={totals.sources} />
            <Total label="Active" value={totals.activeSources} />
            <Total label="Stale" value={totals.staleSources} />
            <Total label="Events" value={totals.events} />
            <Total label="Pending pushes" value={totals.pendingPushes} />
          </Box>

          {status.sources.length === 0 ? (
            <Card variant="outlined">
              <CardContent>
                <Typography variant="h6" component="h2" gutterBottom>
                  Get started
                </Typography>
                <Typography component="ol" sx={{ pl: 2.5, m: 0 }}>
                  <li>
                    <Link component={RouterLink} to="/sources">
                      Add a calendar source
                    </Link>{' '}
                    for your Outlook calendar, then run the connector with a personal access token.
                  </li>
                  <li>
                    <Link component={RouterLink} to="/google">
                      Connect Google Calendar
                    </Link>{' '}
                    so Syncora can push the events.
                  </li>
                </Typography>
              </CardContent>
            </Card>
          ) : (
            <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(2, minmax(0, 1fr))', lg: 'repeat(3, minmax(0, 1fr))' } }}>
              {status.sources.map((source) => (
                <Card key={source.id} variant="outlined" component="section" aria-label={source.name}>
                  <CardContent>
                    <Stack direction="row" spacing={1} sx={{ alignItems: 'center', flexWrap: 'wrap', mb: 1 }} useFlexGap>
                      <Link component={RouterLink} to={`/sources/${source.id}`} variant="h6" underline="hover" sx={{ wordBreak: 'break-word' }}>
                        {source.name}
                      </Link>
                      <Chip label={source.status === 'paused' ? 'Paused' : 'Active'} size="small" color={source.status === 'paused' ? 'default' : 'primary'} />
                      {source.stale && <Chip label="Stale" color="warning" size="small" />}
                    </Stack>
                    <Typography variant="body2" color="text.secondary">
                      Last snapshot: {formatDateTime(source.lastSnapshotAt)}
                    </Typography>
                    <Typography variant="body2" color="text.secondary" component="div">
                      Last push: {formatDateTime(source.lastPushAt)}{' '}
                      {source.lastPushStatus && <Chip label={source.lastPushStatus} size="small" color={pushStatusColor(source.lastPushStatus)} variant="outlined" />}
                    </Typography>
                    <Typography variant="body2" color="text.secondary">
                      {source.eventCount} events
                    </Typography>
                  </CardContent>
                  <CardActions>
                    <Button component={RouterLink} to={`/sources/${source.id}`} size="small">
                      Details
                    </Button>
                    {canWrite && (
                      <Button size="small" onClick={() => void syncNow(source)} disabled={syncing === source.id || source.status === 'paused'}>
                        Sync now
                      </Button>
                    )}
                  </CardActions>
                </Card>
              ))}
            </Box>
          )}
        </Stack>
      )}
    </Container>
  );
}

function Total({ label, value }: { label: string; value: number }) {
  return (
    <Card variant="outlined">
      <CardContent sx={{ py: 1.5, '&:last-child': { pb: 1.5 } }}>
        <Typography variant="h5" component="p">
          {value}
        </Typography>
        <Typography variant="body2" color="text.secondary">
          {label}
        </Typography>
      </CardContent>
    </Card>
  );
}
