// "Syncora lost access to your Google Calendar": raised through the
// notifications slice (`calendar.google_revoked`) by the push job when Google
// refuses the stored token. Content-free: no event text, no token, no address.
import {
  TRANSACTIONAL_EMAIL_HEADERS,
  html,
  plainText,
  renderLayout,
  resolveEmailRenderContext,
  type EmailRenderContext,
  type RenderedEmail,
} from '@marinoscar/platform-api/email';

/** Everything the template renders. */
export interface GoogleRevokedEmailData {
  /** Absolute URL of the Google connection page; the layout omits the button without it. */
  reconnectUrl?: string;
}

const SENTENCE = "Google no longer accepts Syncora's access to your calendar, so pushes to Google are paused.";
const KEPT = 'Snapshots from your connector are still received and kept. Reconnect to resume synchronization.';

/** Render the "Google access revoked" message. */
export function googleRevokedEmail(data: GoogleRevokedEmailData, ctx?: EmailRenderContext): RenderedEmail {
  const context = resolveEmailRenderContext(ctx);
  const bodyHtml = html`<p style="margin:0 0 16px 0;">${SENTENCE}</p>
    <p style="margin:0;">${KEPT}</p>`;
  const cta = data.reconnectUrl ? 'Reconnect Google' : undefined;
  return {
    subject: `${context.appName} lost access to your Google Calendar`,
    html: renderLayout({ title: 'Google Calendar disconnected', previewText: SENTENCE, bodyHtml, ctaLabel: cta, ctaUrl: data.reconnectUrl }, context),
    text: plainText({ title: 'Google Calendar disconnected', lines: [SENTENCE, KEPT], ctaLabel: cta, ctaUrl: data.reconnectUrl }, context),
    headers: { ...TRANSACTIONAL_EMAIL_HEADERS },
  };
}
