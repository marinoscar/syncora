import { useCallback, useEffect, useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import {
  Alert,
  Box,
  Button,
  Card,
  CardContent,
  Chip,
  CircularProgress,
  Container,
  Dialog,
  DialogActions,
  DialogContent,
  DialogContentText,
  DialogTitle,
  Stack,
  Typography,
} from '@mui/material';
import { usePlatformHost } from '@marinoscar/platform-web/core';
import type { GoogleConnectionDto } from '@syncora/contract';

import { errorText, formatDateTime } from './format';

/**
 * Where the OAuth callback sends the browser back (`/google?status=...`;
 * apps/api/src/calendar/google/google.service.ts `completeConnect`).
 */
const CALLBACK_MESSAGES: Record<string, { severity: 'success' | 'warning' | 'error'; text: string }> = {
  connected: { severity: 'success', text: 'Google Calendar is connected.' },
  denied: { severity: 'warning', text: 'Google access was not granted. Connect again when you are ready.' },
  invalid_state: { severity: 'error', text: 'The sign-in link expired or was not valid. Connect again.' },
  no_refresh_token: {
    severity: 'error',
    text: 'Google did not grant lasting access. Remove Syncora from your Google account\'s third-party access, then connect again.',
  },
  scope_missing: { severity: 'error', text: 'Calendar access was not granted. Connect again and allow access to the calendars Syncora creates.' },
  failed: { severity: 'error', text: 'Connecting Google Calendar failed. Try again.' },
};

const STATUS_LABELS: Record<GoogleConnectionDto['status'], { label: string; color: 'success' | 'warning' | 'error' | 'default' }> = {
  connected: { label: 'Connected', color: 'success' },
  revoked: { label: 'Access revoked', color: 'warning' },
  error: { label: 'Error', color: 'error' },
  disconnected: { label: 'Not connected', color: 'default' },
};

/** The user's Google Calendar connection (`/google`). */
export function GooglePage() {
  const { api, viewer } = usePlatformHost();
  const canWrite = viewer.hasPermission('calendar:write');
  const [params] = useSearchParams();
  const callback = params.get('status');
  const callbackMessage = callback ? (CALLBACK_MESSAGES[callback] ?? { severity: 'error' as const, text: 'Connecting Google Calendar failed. Try again.' }) : null;
  const [connection, setConnection] = useState<GoogleConnectionDto | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [confirmOpen, setConfirmOpen] = useState(false);

  const load = useCallback(async () => {
    try {
      setConnection(await api.get<GoogleConnectionDto>('/google'));
      setError(null);
    } catch (e) {
      setError(errorText(e, 'Could not load the Google connection'));
    }
  }, [api]);

  useEffect(() => {
    void load();
  }, [load]);

  const connect = async () => {
    setBusy(true);
    try {
      const { url } = await api.post<{ url: string }>('/google/connect', {});
      window.location.assign(url);
    } catch (e) {
      setError(errorText(e, 'Could not start connecting Google'));
      setBusy(false);
    }
  };

  const disconnect = async () => {
    setBusy(true);
    try {
      await api.post('/google/disconnect', {});
      setConfirmOpen(false);
      await load();
    } catch (e) {
      setError(errorText(e, 'Could not disconnect Google'));
    } finally {
      setBusy(false);
    }
  };

  const status = connection ? STATUS_LABELS[connection.status] : null;

  return (
    <Container maxWidth="md" sx={{ py: { xs: 2, sm: 4 } }}>
      <Typography variant="h4" component="h1" gutterBottom>
        Google Calendar
      </Typography>
      <Typography color="text.secondary" sx={{ mb: 2 }}>
        Syncora creates one calendar per source in your Google account and only ever changes the events it created there.
      </Typography>
      {callbackMessage && (
        <Alert severity={callbackMessage.severity} sx={{ mb: 2 }}>
          {callbackMessage.text}
        </Alert>
      )}
      {error && (
        <Alert severity="error" sx={{ mb: 2 }}>
          {error}
        </Alert>
      )}
      {connection && !connection.configured && (
        <Alert severity="warning" sx={{ mb: 2 }}>
          This deployment has no Google OAuth client configured, so Google Calendar cannot be connected yet. Ask the administrator to set one up.
        </Alert>
      )}
      {!connection && !error && (
        <Box sx={{ display: 'grid', placeItems: 'center', py: 6 }}>
          <CircularProgress aria-label="Loading" />
        </Box>
      )}
      {connection && status && (
        <Card variant="outlined">
          <CardContent>
            <Stack spacing={1}>
              <Stack direction="row" spacing={1} sx={{ alignItems: 'center' }}>
                <Typography variant="h6" component="h2">
                  Status
                </Typography>
                <Chip label={status.label} color={status.color} size="small" />
              </Stack>
              {connection.accountEmail && (
                <Typography sx={{ wordBreak: 'break-word' }}>
                  Account: <strong>{connection.accountEmail}</strong>
                </Typography>
              )}
              {connection.connectedAt && <Typography color="text.secondary">Connected {formatDateTime(connection.connectedAt)}</Typography>}
              {connection.lastErrorCode && <Typography color="error">Last error: {connection.lastErrorCode}</Typography>}
            </Stack>
            {canWrite && (
              <Stack direction={{ xs: 'column', sm: 'row' }} spacing={1} sx={{ mt: 2 }}>
                <Button variant="contained" onClick={() => void connect()} disabled={busy || !connection.configured}>
                  {connection.connected ? 'Reconnect' : 'Connect Google Calendar'}
                </Button>
                {connection.status !== 'disconnected' && (
                  <Button variant="outlined" color="error" onClick={() => setConfirmOpen(true)} disabled={busy}>
                    Disconnect
                  </Button>
                )}
              </Stack>
            )}
          </CardContent>
        </Card>
      )}

      <Dialog open={confirmOpen} onClose={() => setConfirmOpen(false)} aria-labelledby="disconnect-google-title">
        <DialogTitle id="disconnect-google-title">Disconnect Google Calendar?</DialogTitle>
        <DialogContent>
          <DialogContentText>
            Syncora revokes its access and stops pushing events. The calendars it already created stay in Google until you remove them.
          </DialogContentText>
        </DialogContent>
        <DialogActions>
          <Button onClick={() => setConfirmOpen(false)}>Cancel</Button>
          <Button color="error" variant="contained" onClick={() => void disconnect()} disabled={busy}>
            Disconnect
          </Button>
        </DialogActions>
      </Dialog>
    </Container>
  );
}
