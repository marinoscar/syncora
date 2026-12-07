import { useCallback, useEffect, useState, type FormEvent } from 'react';
import { Link as RouterLink } from 'react-router-dom';
import { Alert, Box, Button, Chip, Container, IconButton, List, ListItem, ListItemButton, ListItemText, Stack, TextField, Typography } from '@mui/material';
import DeleteOutlineIcon from '@mui/icons-material/DeleteOutlineOutlined';
import { usePlatformHost } from '@marinoscar/platform-web/core';
import type { SourceDto } from '@syncora/contract';

/** The signed-in user's calendar sources (`GET /api/sources`). */
export function SourcesPage() {
  const { api, viewer } = usePlatformHost();
  const [sources, setSources] = useState<SourceDto[]>([]);
  const [name, setName] = useState('');
  const [error, setError] = useState<string | null>(null);
  const canWrite = viewer.hasPermission('calendar:write');

  const load = useCallback(async () => {
    try {
      setSources(await api.get<SourceDto[]>('/sources'));
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not load sources');
    }
  }, [api]);

  useEffect(() => {
    void load();
  }, [load]);

  const add = async (event: FormEvent) => {
    event.preventDefault();
    if (!name.trim()) return;
    await api.post('/sources', { name });
    setName('');
    await load();
  };

  return (
    <Container maxWidth="md" sx={{ py: 4 }}>
      <Typography variant="h4" component="h1" gutterBottom>
        Calendar sources
      </Typography>
      {error && <Alert severity="error">{error}</Alert>}
      {canWrite && (
        <Box component="form" onSubmit={add} sx={{ mb: 2 }}>
          <Stack direction="row" spacing={1}>
            <TextField label="New source name" value={name} onChange={(e) => setName(e.target.value)} fullWidth size="small" />
            <Button type="submit" variant="contained">
              Add
            </Button>
          </Stack>
        </Box>
      )}
      <List aria-label="Sources">
        {sources.map((source) => (
          <ListItem
            key={source.id}
            disablePadding
            secondaryAction={
              canWrite && (
                <IconButton aria-label={`Delete ${source.name}`} onClick={() => void api.delete(`/sources/${source.id}`).then(load)}>
                  <DeleteOutlineIcon />
                </IconButton>
              )
            }
          >
            <ListItemButton component={RouterLink} to={`/sources/${source.id}`} sx={{ pr: canWrite ? 6 : 2 }}>
              <ListItemText primary={source.name} secondary={`${source.eventCount} events`} />
              {source.stale && <Chip label="Stale" color="warning" size="small" />}
            </ListItemButton>
          </ListItem>
        ))}
      </List>
      {sources.length === 0 && !error && <Typography color="text.secondary">No sources yet.</Typography>}
    </Container>
  );
}
