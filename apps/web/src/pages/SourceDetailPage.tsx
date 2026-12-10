import { useCallback, useEffect, useState, type FormEvent, type ReactNode } from 'react';
import { Link as RouterLink, useNavigate, useParams } from 'react-router-dom';
import {
  Alert,
  Box,
  Button,
  Card,
  CardContent,
  Checkbox,
  Chip,
  CircularProgress,
  Container,
  Dialog,
  DialogActions,
  DialogContent,
  DialogContentText,
  DialogTitle,
  FormControlLabel,
  IconButton,
  Link,
  List,
  ListItem,
  ListItemText,
  MenuItem,
  Stack,
  Table,
  TableBody,
  TableCell,
  TableContainer,
  TableHead,
  TableRow,
  Tab,
  Tabs,
  TextField,
  Tooltip,
  Typography,
} from '@mui/material';
import ContentCopyIcon from '@mui/icons-material/ContentCopy';
import DownloadIcon from '@mui/icons-material/Download';
import { REPO_URL } from '@app/shared';
import { usePlatformHost } from '@marinoscar/platform-web/core';
import {
  LOCATION_MODES,
  PRIVATE_MODES,
  SUBJECT_MODES,
  updateSourceSchema,
  type EventDto,
  type PushRunDto,
  type SnapshotRunDto,
  type SourceDto,
  type SourceWindowDto,
} from '@syncora/contract';

import { errorText, formatDate, formatDateTime, pushStatusColor } from './format';

const SUBJECT_LABELS: Record<(typeof SUBJECT_MODES)[number], string> = {
  generic: 'Generic title for every event',
  actual: 'Real subject (opt-in)',
};
const LOCATION_LABELS: Record<(typeof LOCATION_MODES)[number], string> = {
  omit: 'Leave out',
  actual: 'Copy (links, addresses and phone numbers removed)',
};
const PRIVATE_LABELS: Record<(typeof PRIVATE_MODES)[number], string> = {
  availability_only: 'Availability only',
  apply_policy: 'Same policy as other events',
};

/** The policy fields the editor changes. */
interface PolicyForm {
  subjectMode: SourceDto['subjectMode'];
  genericTitle: string;
  locationMode: SourceDto['locationMode'];
  privateMode: SourceDto['privateMode'];
  pastDays: string;
  futureDays: string;
  pushIntervalMinutes: string;
  staleAfterHours: string;
}

const toForm = (source: SourceDto): PolicyForm => ({
  subjectMode: source.subjectMode,
  genericTitle: source.genericTitle,
  locationMode: source.locationMode,
  privateMode: source.privateMode,
  pastDays: String(source.pastDays),
  futureDays: String(source.futureDays),
  pushIntervalMinutes: String(source.pushIntervalMinutes),
  staleAfterHours: String(source.staleAfterHours),
});

const PREVIEW_DAYS = 14;

/** One source (`/sources/:id`): its policy, actions, the events preview, histories and connector setup. */
export function SourceDetailPage() {
  const { id = '' } = useParams<{ id: string }>();
  const navigate = useNavigate();
  const { api, viewer } = usePlatformHost();
  const canWrite = viewer.hasPermission('calendar:write');
  const [source, setSource] = useState<SourceDto | null>(null);
  const [form, setForm] = useState<PolicyForm | null>(null);
  const [window_, setWindow] = useState<SourceWindowDto | null>(null);
  const [events, setEvents] = useState<EventDto[]>([]);
  const [snapshots, setSnapshots] = useState<SnapshotRunDto[]>([]);
  const [pushes, setPushes] = useState<PushRunDto[]>([]);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [message, setMessage] = useState<{ severity: 'success' | 'warning' | 'error'; text: string } | null>(null);
  const [busy, setBusy] = useState(false);
  const [removeOpen, setRemoveOpen] = useState(false);
  const [alsoDelete, setAlsoDelete] = useState(false);

  const loadSource = useCallback(async () => {
    const loaded = await api.get<SourceDto>(`/sources/${id}`);
    setSource(loaded);
    setForm(toForm(loaded));
  }, [api, id]);

  const loadDetails = useCallback(async () => {
    const from = new Date();
    const to = new Date(from.getTime() + PREVIEW_DAYS * 24 * 60 * 60 * 1000);
    const query = new URLSearchParams({ from: from.toISOString(), to: to.toISOString(), sourceId: id, limit: '200' });
    const [w, ev, sn, pu] = await Promise.allSettled([
      api.get<SourceWindowDto>(`/sources/${id}/window`),
      api.get<EventDto[]>(`/events?${query.toString()}`),
      api.get<SnapshotRunDto[]>(`/sources/${id}/snapshots`),
      api.get<PushRunDto[]>(`/sources/${id}/pushes`),
    ]);
    if (w.status === 'fulfilled') setWindow(w.value);
    if (ev.status === 'fulfilled') setEvents(ev.value);
    if (sn.status === 'fulfilled') setSnapshots(sn.value);
    if (pu.status === 'fulfilled') setPushes(pu.value);
  }, [api, id]);

  useEffect(() => {
    void (async () => {
      try {
        await loadSource();
        setLoadError(null);
        await loadDetails();
      } catch (e) {
        setLoadError(errorText(e, 'Could not load the source'));
      }
    })();
  }, [loadSource, loadDetails]);

  const save = async (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    const patch = {
      subjectMode: form.subjectMode,
      genericTitle: form.genericTitle,
      locationMode: form.locationMode,
      privateMode: form.privateMode,
      pastDays: Number(form.pastDays),
      futureDays: Number(form.futureDays),
      pushIntervalMinutes: Number(form.pushIntervalMinutes),
      staleAfterHours: Number(form.staleAfterHours),
    };
    const parsed = updateSourceSchema.safeParse(patch);
    if (!parsed.success) {
      const issue = parsed.error.issues[0];
      setMessage({ severity: 'error', text: `${issue?.path.join('.') || 'Policy'}: ${issue?.message ?? 'invalid value'}` });
      return;
    }
    setBusy(true);
    try {
      const updated = await api.patch<SourceDto>(`/sources/${id}`, parsed.data);
      setSource(updated);
      setForm(toForm(updated));
      setMessage({ severity: 'success', text: 'Policy saved. The connector applies it from its next snapshot.' });
      await loadDetails();
    } catch (e) {
      setMessage({ severity: 'error', text: errorText(e, 'Could not save the policy') });
    } finally {
      setBusy(false);
    }
  };

  const togglePause = async () => {
    if (!source) return;
    setBusy(true);
    try {
      const updated = await api.patch<SourceDto>(`/sources/${id}`, { status: source.status === 'paused' ? 'active' : 'paused' });
      setSource(updated);
      setMessage({ severity: 'success', text: updated.status === 'paused' ? 'Source paused.' : 'Source resumed.' });
    } catch (e) {
      setMessage({ severity: 'error', text: errorText(e, 'Could not change the status') });
    } finally {
      setBusy(false);
    }
  };

  const syncNow = async () => {
    setBusy(true);
    try {
      const result = await api.post<{ queued: boolean }>(`/sources/${id}/sync`, {});
      setMessage(
        result.queued
          ? { severity: 'success', text: 'A push to Google is queued.' }
          : { severity: 'warning', text: 'Connect Google Calendar before syncing.' },
      );
      await loadDetails();
    } catch (e) {
      setMessage({ severity: 'error', text: errorText(e, 'Could not queue the sync') });
    } finally {
      setBusy(false);
    }
  };

  const removeSynced = async () => {
    setBusy(true);
    try {
      await api.post(`/sources/${id}/remove-synced?deleteSource=${alsoDelete ? 'true' : 'false'}`, {});
      setRemoveOpen(false);
      if (alsoDelete) {
        navigate('/sources');
        return;
      }
      setMessage({ severity: 'success', text: 'Removing the synced events from Google. The source is paused.' });
      await loadSource();
    } catch (e) {
      setMessage({ severity: 'error', text: errorText(e, 'Could not remove the synced events') });
    } finally {
      setBusy(false);
    }
  };

  if (loadError) {
    return (
      <Container maxWidth="md" sx={{ py: 4 }}>
        <Alert severity="error">{loadError}</Alert>
        <Button component={RouterLink} to="/sources" sx={{ mt: 2 }}>
          Back to sources
        </Button>
      </Container>
    );
  }
  if (!source || !form) {
    return (
      <Box sx={{ display: 'grid', placeItems: 'center', py: 6 }}>
        <CircularProgress aria-label="Loading" />
      </Box>
    );
  }

  const apiBase = `${window.location.origin}/api`;
  const field = (key: keyof PolicyForm) => ({
    value: form[key],
    onChange: (e: { target: { value: string } }) => setForm({ ...form, [key]: e.target.value }),
    disabled: !canWrite,
    fullWidth: true,
    size: 'small' as const,
  });

  return (
    <Container maxWidth="lg" sx={{ py: { xs: 2, sm: 4 } }}>
      <Link component={RouterLink} to="/sources" variant="body2">
        Sources
      </Link>
      <Stack direction={{ xs: 'column', sm: 'row' }} spacing={1} sx={{ alignItems: { sm: 'center' }, mt: 1, mb: 2 }} useFlexGap>
        <Typography variant="h4" component="h1" sx={{ wordBreak: 'break-word' }}>
          {source.name}
        </Typography>
        <Stack direction="row" spacing={1}>
          <Chip label={source.status === 'paused' ? 'Paused' : 'Active'} color={source.status === 'paused' ? 'default' : 'primary'} size="small" />
          {source.stale && <Chip label="Stale" color="warning" size="small" />}
        </Stack>
      </Stack>
      {message && (
        <Alert severity={message.severity} onClose={() => setMessage(null)} sx={{ mb: 2 }}>
          {message.text}
        </Alert>
      )}
      {canWrite && (
        <Stack direction={{ xs: 'column', sm: 'row' }} spacing={1} sx={{ mb: 3 }}>
          <Button variant="contained" onClick={() => void syncNow()} disabled={busy || source.status === 'paused'}>
            Sync now
          </Button>
          <Button variant="outlined" onClick={() => void togglePause()} disabled={busy}>
            {source.status === 'paused' ? 'Resume' : 'Pause'}
          </Button>
          <Button variant="outlined" color="error" onClick={() => setRemoveOpen(true)} disabled={busy}>
            Remove synced events
          </Button>
        </Stack>
      )}

      <Stack spacing={3}>
        <Section title="Field policy">
          <Typography variant="body2" color="text.secondary" sx={{ mb: 2 }}>
            What Syncora keeps and shows in Google. The connector applies it before sending, and the server applies it again before storing.
          </Typography>
          <Box component="form" onSubmit={save} aria-label="Field policy">
            <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(2, minmax(0, 1fr))' } }}>
              <TextField select label="Title" {...field('subjectMode')}>
                {SUBJECT_MODES.map((mode) => (
                  <MenuItem key={mode} value={mode}>
                    {SUBJECT_LABELS[mode]}
                  </MenuItem>
                ))}
              </TextField>
              <TextField label="Generic title" {...field('genericTitle')} />
              <TextField select label="Location" {...field('locationMode')}>
                {LOCATION_MODES.map((mode) => (
                  <MenuItem key={mode} value={mode}>
                    {LOCATION_LABELS[mode]}
                  </MenuItem>
                ))}
              </TextField>
              <TextField select label="Private events" {...field('privateMode')}>
                {PRIVATE_MODES.map((mode) => (
                  <MenuItem key={mode} value={mode}>
                    {PRIVATE_LABELS[mode]}
                  </MenuItem>
                ))}
              </TextField>
              <TextField label="Past days" type="number" {...field('pastDays')} />
              <TextField label="Future days" type="number" {...field('futureDays')} />
              <TextField label="Push interval (minutes)" type="number" {...field('pushIntervalMinutes')} />
              <TextField label="Stale after (hours)" type="number" {...field('staleAfterHours')} />
            </Box>
            {canWrite && (
              <Button type="submit" variant="contained" sx={{ mt: 2 }} disabled={busy}>
                Save policy
              </Button>
            )}
          </Box>
        </Section>

        <Section title={`Next ${PREVIEW_DAYS} days in Google`}>
          <Typography variant="body2" color="text.secondary" sx={{ mb: 1 }}>
            Exactly the title and location each event will have in {source.destinationCalendarName ?? 'the Syncora calendar'}.
          </Typography>
          {events.length === 0 ? (
            <Typography color="text.secondary">No events in the next {PREVIEW_DAYS} days.</Typography>
          ) : (
            <List dense aria-label="Events preview" disablePadding>
              {events.map((event) => (
                <ListItem key={event.id} divider disableGutters>
                  <ListItemText
                    primary={event.title}
                    secondary={
                      <>
                        {event.allDay ? `${formatDate(event.start)} (all day)` : `${formatDateTime(event.start)} – ${formatDateTime(event.end)}`}
                        {event.location ? ` · ${event.location}` : ''}
                      </>
                    }
                    slotProps={{ primary: { sx: { wordBreak: 'break-word' } }, secondary: { sx: { wordBreak: 'break-word' } } }}
                  />
                  <Chip label={event.pushState} size="small" variant="outlined" sx={{ ml: 1 }} />
                </ListItem>
              ))}
            </List>
          )}
        </Section>

        <Section title="Snapshot history">
          {snapshots.length === 0 ? (
            <Typography color="text.secondary">No snapshots yet.</Typography>
          ) : (
            <TableContainer sx={{ overflowX: 'auto' }}>
              <Table size="small" aria-label="Snapshot history">
                <TableHead>
                  <TableRow>
                    <TableCell>Time</TableCell>
                    <TableCell>Status</TableCell>
                    <TableCell align="right">Received</TableCell>
                    <TableCell align="right">Added</TableCell>
                    <TableCell align="right">Updated</TableCell>
                    <TableCell align="right">Deleted</TableCell>
                    <TableCell>Error</TableCell>
                  </TableRow>
                </TableHead>
                <TableBody>
                  {snapshots.map((run) => (
                    <TableRow key={run.id}>
                      <TableCell sx={{ whiteSpace: 'nowrap' }}>{formatDateTime(run.createdAt)}</TableCell>
                      <TableCell sx={{ whiteSpace: 'nowrap' }}>
                        <Chip label={run.status} size="small" color={pushStatusColor(run.status)} variant="outlined" />
                        {!run.complete && <Chip label="partial" size="small" sx={{ ml: 0.5 }} />}
                      </TableCell>
                      <TableCell align="right">{run.received}</TableCell>
                      <TableCell align="right">{run.added}</TableCell>
                      <TableCell align="right">{run.updated}</TableCell>
                      <TableCell align="right">{run.deleted}</TableCell>
                      <TableCell>{run.errorCode ?? '—'}</TableCell>
                    </TableRow>
                  ))}
                </TableBody>
              </Table>
            </TableContainer>
          )}
        </Section>

        <Section title="Push history">
          {pushes.length === 0 ? (
            <Typography color="text.secondary">No pushes yet.</Typography>
          ) : (
            <TableContainer sx={{ overflowX: 'auto' }}>
              <Table size="small" aria-label="Push history">
                <TableHead>
                  <TableRow>
                    <TableCell>Started</TableCell>
                    <TableCell>Trigger</TableCell>
                    <TableCell>Status</TableCell>
                    <TableCell align="right">Created</TableCell>
                    <TableCell align="right">Updated</TableCell>
                    <TableCell align="right">Deleted</TableCell>
                    <TableCell align="right">Failed</TableCell>
                    <TableCell>Error</TableCell>
                  </TableRow>
                </TableHead>
                <TableBody>
                  {pushes.map((run) => (
                    <TableRow key={run.id}>
                      <TableCell sx={{ whiteSpace: 'nowrap' }}>{formatDateTime(run.startedAt)}</TableCell>
                      <TableCell>{run.trigger}</TableCell>
                      <TableCell>
                        <Chip label={run.status} size="small" color={pushStatusColor(run.status)} variant="outlined" />
                      </TableCell>
                      <TableCell align="right">{run.created}</TableCell>
                      <TableCell align="right">{run.updated}</TableCell>
                      <TableCell align="right">{run.deleted}</TableCell>
                      <TableCell align="right">{run.failed}</TableCell>
                      <TableCell>{run.errorCode ?? '—'}</TableCell>
                    </TableRow>
                  ))}
                </TableBody>
              </Table>
            </TableContainer>
          )}
        </Section>

        <Section title="Connector setup">
          <Stack spacing={1.5}>
            <Value label="API base" value={apiBase} />
            <Value label="Source id" value={source.id} />
            <Typography variant="body2">
              Scan window: {window_ ? `${formatDateTime(window_.start)} to ${formatDateTime(window_.end)}` : `${source.pastDays} days back, ${source.futureDays} days ahead`}
            </Typography>
            <Typography variant="body2">
              The connector authenticates with a personal access token.{' '}
              <Link component={RouterLink} to="/settings/tokens">
                Create a personal access token
              </Link>
              .
            </Typography>
            <ConnectorSetupTabs sourceId={source.id} origin={window.location.origin} apiBase={apiBase} />
          </Stack>
        </Section>
      </Stack>

      <Dialog open={removeOpen} onClose={() => setRemoveOpen(false)} aria-labelledby="remove-synced-title">
        <DialogTitle id="remove-synced-title">Remove synced events?</DialogTitle>
        <DialogContent>
          <DialogContentText>
            Syncora deletes the calendar it created for this source in Google, with every event in it, and pauses the source. Events you created yourself are never touched.
          </DialogContentText>
          <FormControlLabel
            sx={{ mt: 1 }}
            control={<Checkbox checked={alsoDelete} onChange={(e) => setAlsoDelete(e.target.checked)} />}
            label="Also delete this source"
          />
        </DialogContent>
        <DialogActions>
          <Button onClick={() => setRemoveOpen(false)}>Cancel</Button>
          <Button color="error" variant="contained" onClick={() => void removeSynced()} disabled={busy}>
            Remove
          </Button>
        </DialogActions>
      </Dialog>
    </Container>
  );
}

function Section({ title, children }: { title: string; children: ReactNode }) {
  return (
    <Card variant="outlined" component="section" aria-label={title}>
      <CardContent>
        <Typography variant="h6" component="h2" gutterBottom>
          {title}
        </Typography>
        {children}
      </CardContent>
    </Card>
  );
}

const WINDOWS_CONNECTOR_GUIDE = `${REPO_URL}/blob/main/connectors/windows/README.md`;
const WINDOWS_CONNECTOR_RELEASES = `${REPO_URL}/releases/latest`;

/** The connector setup's tabs: the Windows connector (the default) and the CLI or any HTTP client. */
function ConnectorSetupTabs({ sourceId, origin, apiBase }: { sourceId: string; origin: string; apiBase: string }) {
  const [tab, setTab] = useState<'windows' | 'cli'>('windows');
  const installCommand = `powershell -ExecutionPolicy Bypass -File .\\Install-SyncoraConnector.ps1 -ServerUrl ${origin} -SourceId ${sourceId}`;
  return (
    <Box>
      <Tabs value={tab} onChange={(_e, value: 'windows' | 'cli') => setTab(value)} aria-label="Connector" sx={{ borderBottom: 1, borderColor: 'divider' }}>
        <Tab label="Windows" value="windows" id="connector-tab-windows" aria-controls="connector-panel-windows" />
        <Tab label="CLI and API" value="cli" id="connector-tab-cli" aria-controls="connector-panel-cli" />
      </Tabs>
      {tab === 'windows' && (
        <Stack spacing={1.5} sx={{ pt: 2 }} role="tabpanel" id="connector-panel-windows" aria-labelledby="connector-tab-windows">
          <Typography variant="body2">
            The Windows connector reads Classic Outlook on your PC, applies your privacy settings there and sends this source&apos;s events every hour, without
            a window. It needs Windows 10 or 11, Classic Outlook and no administrator rights.
          </Typography>
          <Box>
            <Button variant="contained" href={WINDOWS_CONNECTOR_RELEASES} target="_blank" rel="noopener noreferrer" startIcon={<DownloadIcon />}>
              Download the Windows connector
            </Button>
          </Box>
          <Typography variant="body2" color="text.secondary">
            Download <code>syncora-connector-windows-&lt;version&gt;.zip</code> from the latest release and compare its SHA-256 with the{' '}
            <code>.sha256</code> file beside it (<code>Get-FileHash .\syncora-connector-windows-*.zip</code>) before you extract it.
          </Typography>
          <CodeBlock label="Install command (PowerShell, in the extracted folder)" code={installCommand} />
          <Typography variant="body2">
            The installer asks for your personal access token, shows what would be sent, then schedules the connector.{' '}
            <Link href={WINDOWS_CONNECTOR_GUIDE} target="_blank" rel="noopener noreferrer">
              Windows connector guide
            </Link>
          </Typography>
        </Stack>
      )}
      {tab === 'cli' && (
        <Stack spacing={1.5} sx={{ pt: 2 }} role="tabpanel" id="connector-panel-cli" aria-labelledby="connector-tab-cli">
          <CodeBlock label="With the Syncora CLI" code={`syncora snapshot push --source ${sourceId} snapshot.json`} />
          <CodeBlock
            label="With curl"
            code={[
              `curl -X POST ${apiBase}/sources/${sourceId}/snapshots \\`,
              `  -H "Authorization: Bearer pat_..." \\`,
              `  -H "Idempotency-Key: $(uuidgen)" \\`,
              `  -H "Content-Type: application/json" \\`,
              `  --data @snapshot.json`,
            ].join('\n')}
          />
        </Stack>
      )}
    </Box>
  );
}

function copy(text: string) {
  void navigator.clipboard?.writeText(text).catch(() => undefined);
}

function Value({ label, value }: { label: string; value: string }) {
  return (
    <Box>
      <Typography variant="body2" color="text.secondary">
        {label}
      </Typography>
      <Stack direction="row" spacing={0.5} sx={{ alignItems: 'center' }}>
        <Typography component="code" sx={{ fontFamily: 'monospace', wordBreak: 'break-all' }}>
          {value}
        </Typography>
        <Tooltip title="Copy">
          <IconButton size="small" aria-label={`Copy ${label}`} onClick={() => copy(value)}>
            <ContentCopyIcon fontSize="inherit" />
          </IconButton>
        </Tooltip>
      </Stack>
    </Box>
  );
}

function CodeBlock({ label, code }: { label: string; code: string }) {
  return (
    <Box>
      <Stack direction="row" sx={{ alignItems: 'center', justifyContent: 'space-between' }}>
        <Typography variant="body2" color="text.secondary">
          {label}
        </Typography>
        <Tooltip title="Copy">
          <IconButton size="small" aria-label={`Copy ${label}`} onClick={() => copy(code)}>
            <ContentCopyIcon fontSize="inherit" />
          </IconButton>
        </Tooltip>
      </Stack>
      <Box
        component="pre"
        sx={{ m: 0, p: 1.5, bgcolor: 'action.hover', borderRadius: 1, overflowX: 'auto', fontSize: '0.8125rem', fontFamily: 'monospace' }}
      >
        {code}
      </Box>
    </Box>
  );
}
