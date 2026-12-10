// The app's domain error codes. The platform's HttpExceptionFilter keeps a
// payload `code` only when it is registered here for the status the exception
// carries; anything else answers the status's default code (`BAD_REQUEST`).
// Imported for its side effect by `./registrations` (before bootstrap).
import { registerErrorCode } from '@marinoscar/platform-api/core';

registerErrorCode({
  code: 'INVALID_SNAPSHOT',
  status: 400,
  description: 'The snapshot does not match the contract. `details.issues` lists `path: message` lines, never a submitted value.',
});
registerErrorCode({
  code: 'INVALID_IDEMPOTENCY_KEY',
  status: 400,
  description: 'The Idempotency-Key header is not 8-128 characters of [A-Za-z0-9._:-].',
});
registerErrorCode({
  code: 'GOOGLE_NOT_CONFIGURED',
  status: 503,
  description: 'Google sign-in credentials are not configured on this deployment.',
});
