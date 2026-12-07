// The per-user credential purpose holding a user's Google refresh token,
// registered at import time, before bootstrap (src/platform/platform.ts
// imports this file). PERMANENT once rows exist: never rename it.
import { registerUserCredentialPurpose } from '@marinoscar/platform-api/credentials';

export const GOOGLE_CALENDAR_CREDENTIAL_PURPOSE = 'google_calendar';
export const GOOGLE_CALENDAR_CREDENTIAL_NAME = 'default';

registerUserCredentialPurpose({
  purpose: GOOGLE_CALENDAR_CREDENTIAL_PURPOSE,
  label: 'Google Calendar',
  description: 'The refresh token Syncora uses to keep your Syncora calendar in Google up to date.',
  system: null,
  org: null,
  fallback: [],
});
