import type { ModelOwnershipDef, UserOwnedModelDef } from '@marinoscar/platform-api/core';

type CalendarModel = 'CalendarSource' | 'CalendarSnapshot' | 'CalendarEvent' | 'CalendarPush' | 'GoogleConnection';

/**
 * Syncora's user-owned models (core's user-owned data registry), registered
 * after the platform's by `src/platform/registrations.ts`. Each `purge`
 * matches the relation's `onDelete: Cascade`.
 */
export const APP_USER_OWNED_MODELS: readonly UserOwnedModelDef<CalendarModel>[] = [
  { model: 'CalendarSource', ownerField: 'userId', purge: 'delete', export: 'include', rationale: "The user's calendar sources and their field policies." },
  { model: 'CalendarSnapshot', ownerField: 'userId', purge: 'delete', export: 'include', rationale: 'Snapshot history of the user’s sources: counts and outcomes only.' },
  { model: 'CalendarEvent', ownerField: 'userId', purge: 'delete', export: 'include', rationale: 'The user’s synchronized events, as filtered by their own policy.' },
  { model: 'CalendarPush', ownerField: 'userId', purge: 'delete', export: 'include', rationale: 'Push history of the user’s sources: counts and outcomes only.' },
  { model: 'GoogleConnection', ownerField: 'userId', purge: 'delete', export: 'include', rationale: 'Metadata of the user’s Google connection; the token lives in the credential store.' },
];

/** Ownership kinds: all personal, no organization. */
export const APP_MODEL_OWNERSHIP: readonly ModelOwnershipDef<CalendarModel>[] = [
  { model: 'CalendarSource', kind: 'user', rationale: 'A calendar source is personal to the user who created it.' },
  { model: 'CalendarSnapshot', kind: 'user', rationale: 'Belongs to a personal source.' },
  { model: 'CalendarEvent', kind: 'user', rationale: 'Belongs to a personal source.' },
  { model: 'CalendarPush', kind: 'user', rationale: 'Belongs to a personal source.' },
  { model: 'GoogleConnection', kind: 'user', rationale: 'A personal Google account connection.' },
];
