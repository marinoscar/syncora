import CalendarMonthOutlinedIcon from '@mui/icons-material/CalendarMonthOutlined';
import EventNoteOutlinedIcon from '@mui/icons-material/EventNoteOutlined';
import { identityUserSettingsSections } from '@marinoscar/platform-web/identity/ui';
import type { SettingsSectionDef } from '@marinoscar/platform-web/settings/ui';
import { DANGER_ZONE_GROUP_LABEL } from '@marinoscar/platform-web/user-data/headless';
import { dangerZoneSettingsPage } from '@marinoscar/platform-web/user-data/ui';

import { sliceUserCards } from '../slices/manifest';
import { composeSections } from '../slices/sections';

/**
 * The core's per-user groups. `Account` is empty on purpose: the optional
 * slices (`packages/shared/slices.json`) append to it (Profile, Notifications,
 * Get started) and to `Security` (AI keys), and add their own groups (Sharing,
 * Your data) before the Danger Zone.
 */
const CORE_USER_SECTIONS: SettingsSectionDef[] = [
  { label: 'Account', cards: [] },
  // `Connected apps` (the OAuth server's grants) shows only while the server is on (`feature: 'oauthServer'`).
  { label: 'Security', cards: [...identityUserSettingsSections.security, ...identityUserSettingsSections.connectedApps] },
  {
    label: 'Calendar',
    cards: [
      {
        title: 'Calendar sources',
        description: 'Your Outlook calendars, their field policies and sync health.',
        Icon: EventNoteOutlinedIcon,
        path: '/sources',
        permission: 'calendar:read',
      },
      {
        title: 'Google Calendar',
        description: 'Connect, reconnect or disconnect the Google account Syncora pushes to.',
        Icon: CalendarMonthOutlinedIcon,
        path: '/google',
        permission: 'calendar:read',
      },
    ],
  },
  // `Danger Zone` stays LAST (docs/specs/settings-ui.md): add new groups above it.
  { label: DANGER_ZONE_GROUP_LABEL, cards: [{ ...dangerZoneSettingsPage.card, Icon: dangerZoneSettingsPage.Icon }] },
];

/**
 * The per-user settings hub (`/settings`). The Calendar cards are the app's own:
 * `calendar:read` is the permission `GET /api/sources` enforces
 * (apps/api/src/calendar/sources.controller.ts). APPEND new cards; an optional
 * slice's card is declared in `src/slices/<id>.tsx`.
 */
export const USER_SETTINGS_SECTIONS: SettingsSectionDef[] = composeSections(CORE_USER_SECTIONS, sliceUserCards);
