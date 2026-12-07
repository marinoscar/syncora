/** Presentation helpers shared by the calendar pages. */

/** A short local date and time, or a dash when there is none. */
export function formatDateTime(iso: string | null | undefined): string {
  if (!iso) return '—';
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return '—';
  return date.toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
}

/** A local date only. */
export function formatDate(iso: string | null | undefined): string {
  if (!iso) return '—';
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return '—';
  return date.toLocaleDateString(undefined, { dateStyle: 'medium' });
}

/** An API error's message, or a fallback. */
export function errorText(error: unknown, fallback: string): string {
  return error instanceof Error && error.message ? error.message : fallback;
}

/** The chip colour of a push status. */
export function pushStatusColor(status: string | null | undefined): 'success' | 'warning' | 'error' | 'info' | 'default' {
  switch (status) {
    case 'succeeded':
    case 'applied':
      return 'success';
    case 'partial':
    case 'replayed':
      return 'warning';
    case 'failed':
    case 'rejected':
      return 'error';
    case 'running':
      return 'info';
    default:
      return 'default';
  }
}
