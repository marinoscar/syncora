import { useState } from 'react';
import { Alert, Box, Card, CardContent, CircularProgress, Container, FormControlLabel, Stack, Switch, Typography } from '@mui/material';
import { usePlatformHost } from '@marinoscar/platform-web/core';
import { useSystemSettings } from '@marinoscar/platform-web/settings/headless';

/** The `syncora` namespace of the system settings document (apps/api/src/calendar/syncora.settings.ts). */
export interface SyncoraSettings {
  mcpEnabled: boolean;
  pushPaused: boolean;
}

interface SyncoraSystemSettings {
  version: number;
  syncora?: SyncoraSettings;
}

const DEFAULTS: SyncoraSettings = { mcpEnabled: false, pushPaused: false };

/** Administration → Syncora (`/admin/settings/syncora`): the MCP server switch and the push pause. */
export function SyncoraSettingsPage() {
  const { viewer } = usePlatformHost();
  const canWrite = viewer.hasPermission('system_settings:write');
  const { settings, isLoading, isSaving, error, updateSettings } = useSystemSettings<SyncoraSystemSettings>();
  const [saveError, setSaveError] = useState<string | null>(null);
  const current = { ...DEFAULTS, ...settings?.syncora };

  const set = async (key: keyof SyncoraSettings, value: boolean) => {
    setSaveError(null);
    try {
      await updateSettings({ syncora: { ...current, [key]: value } });
    } catch (e) {
      setSaveError(e instanceof Error && e.message ? e.message : 'Could not save the setting');
    }
  };

  return (
    <Container maxWidth="md" sx={{ py: { xs: 2, sm: 4 } }}>
      <Typography variant="h4" component="h1" gutterBottom>
        Syncora
      </Typography>
      {(error || saveError) && (
        <Alert severity="error" sx={{ mb: 2 }}>
          {saveError ?? error}
        </Alert>
      )}
      {!canWrite && settings && (
        <Alert severity="info" sx={{ mb: 2 }}>
          You can view these settings; changing them needs the system settings write permission.
        </Alert>
      )}
      {isLoading && !settings ? (
        <Box sx={{ display: 'grid', placeItems: 'center', py: 6 }}>
          <CircularProgress aria-label="Loading" />
        </Box>
      ) : (
        settings && (
          <Stack spacing={2}>
            <Card variant="outlined">
              <CardContent>
                <FormControlLabel
                  control={
                    <Switch checked={current.mcpEnabled} onChange={(e) => void set('mcpEnabled', e.target.checked)} disabled={!canWrite || isSaving} />
                  }
                  label="MCP server enabled"
                />
                <Typography variant="body2" color="text.secondary">
                  Lets AI assistants read the synchronized calendar through the MCP server at <code>/api/mcp</code>, with each user&apos;s own access.
                  Off by default: no assistant can connect until it is switched on.
                </Typography>
              </CardContent>
            </Card>
            <Card variant="outlined">
              <CardContent>
                <FormControlLabel
                  control={
                    <Switch checked={current.pushPaused} onChange={(e) => void set('pushPaused', e.target.checked)} disabled={!canWrite || isSaving} />
                  }
                  label="Pause pushes to Google"
                />
                <Typography variant="body2" color="text.secondary">
                  Stops every push to Google for all users, scheduled or started with Sync now. Connectors can still submit snapshots; pushes resume when this is switched off.
                </Typography>
              </CardContent>
            </Card>
          </Stack>
        )
      )}
    </Container>
  );
}
