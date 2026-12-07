/**
 * Syncora's permissions, as data (the app's part of `src/platform/permissions.ts`).
 * The exact strings the controllers enforce and the web cards declare.
 */
export const CALENDAR_PERMISSIONS = {
  CALENDAR_READ: {
    id: 'calendar:read',
    description: 'Read own calendar sources, synchronized events and sync status',
    scope: 'org',
    defaultGrants: ['contributor', 'viewer', 'org_admin'],
  },
  CALENDAR_WRITE: {
    id: 'calendar:write',
    description: 'Manage own calendar sources, submit snapshots, connect Google and run synchronization',
    scope: 'org',
    defaultGrants: ['contributor', 'org_admin'],
  },
} as const;

export const CALENDAR_READ = CALENDAR_PERMISSIONS.CALENDAR_READ.id;
export const CALENDAR_WRITE = CALENDAR_PERMISSIONS.CALENDAR_WRITE.id;
