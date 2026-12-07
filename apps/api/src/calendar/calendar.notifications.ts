import type { BrowserNotificationTemplate, NotificationRegistration } from '@marinoscar/platform-api/notifications';

/** Raised by the push job when Google refuses the stored token. Permanent key. */
export const GOOGLE_REVOKED_EVENT = 'calendar.google_revoked';

const browserTemplate: BrowserNotificationTemplate = () => ({
  title: 'Google Calendar disconnected',
  body: 'Syncora lost access to your Google Calendar. Reconnect to resume synchronization.',
  link: '/google',
});

/** Syncora's notifications. Content-free: no event text ever. */
export const CALENDAR_NOTIFICATIONS: readonly NotificationRegistration[] = [
  {
    event: {
      key: GOOGLE_REVOKED_EVENT,
      label: 'Google Calendar access lost',
      description: 'Sent when Google stops accepting Syncora’s access, so synchronization is paused.',
      channels: ['email', 'browser'],
      defaultEnabled: true,
    },
    emailTemplate: 'google-revoked',
    browserTemplate,
  },
];
