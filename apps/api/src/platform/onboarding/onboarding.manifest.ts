// =============================================================================
// The onboarding manifest: the facts and steps this app has
// =============================================================================
//
// Registered at import time by `./onboarding.slice.ts`, before bootstrap. A
// FACT is the only thing that may read anything (the database, the Doctor, a
// feature switch) and is resolved at most once per request, only when a step
// that applies needs it; a STEP is data plus two synchronous functions over
// facts. A step id is permanent (it is stored in a user's `skipped` list).
//
// The platform ships nine steps; this app keeps the ones whose page exists in
// the slices it mounts (a step that links to `/admin/settings/storage` makes no
// sense without the storage slice), then adds its own.
// =============================================================================

import {
  ONBOARDING_STEP_IDS,
  PLATFORM_ONBOARDING_FACTS,
  PLATFORM_ONBOARDING_STEPS,
  registerOnboardingFact,
  registerOnboardingStep,
  type OnboardingFactDef,
  type OnboardingStepDef,
} from '@marinoscar/platform-api/onboarding';

import { PrismaService } from '../../prisma/prisma.service';
import type { EnabledSlices, SliceId } from '../slices/slice';

/** The slice whose page a platform step links to; a step not listed is always kept. */
const STEP_OWNER: Readonly<Record<string, SliceId>> = {
  [ONBOARDING_STEP_IDS.STORAGE]: 'storage',
  [ONBOARDING_STEP_IDS.EMAIL]: 'email',
  [ONBOARDING_STEP_IDS.AI]: 'ai',
  [ONBOARDING_STEP_IDS.PUSH]: 'notifications',
  [ONBOARDING_STEP_IDS.BACKUP]: 'db-backup',
  // The profile page (name and picture) ships with the storage slice's web side.
  [ONBOARDING_STEP_IDS.PROFILE]: 'storage',
  [ONBOARDING_STEP_IDS.NOTIFICATIONS]: 'notifications',
};

/** How many calendar sources the caller has. */
export const SOURCE_COUNT_FACT = 'calendar.sourceCount';
/** Whether the caller connected Google Calendar. */
export const GOOGLE_CONNECTED_FACT = 'calendar.googleConnected';

export const APP_ONBOARDING_FACTS: readonly OnboardingFactDef[] = [
  {
    id: SOURCE_COUNT_FACT,
    resolve: (ctx) => ctx.get(PrismaService).calendarSource.count({ where: { userId: ctx.caller.id } }),
  },
  {
    id: GOOGLE_CONNECTED_FACT,
    resolve: async (ctx) =>
      (await ctx.get(PrismaService).googleConnection.count({ where: { userId: ctx.caller.id, status: 'connected' } })) > 0,
  },
];

/** Syncora's two setup steps: add a calendar source, connect Google. */
export const APP_ONBOARDING_STEPS: readonly OnboardingStepDef[] = [
  {
    id: 'calendar.first-source',
    audience: 'user',
    tier: 'recommended',
    order: 5,
    title: 'Add your Outlook calendar',
    description: 'Create a source, choose which fields leave your computer, then point the connector at it.',
    actionLabel: 'Open sources',
    href: '/sources',
    permission: 'calendar:read',
    skippable: true,
    facts: [SOURCE_COUNT_FACT],
    evaluate: (facts) => ({ status: (facts[SOURCE_COUNT_FACT] as number) > 0 ? 'done' : 'todo' }),
  },
  {
    id: 'calendar.connect-google',
    audience: 'user',
    tier: 'recommended',
    order: 6,
    title: 'Connect Google Calendar',
    description: 'Authorize Syncora to create its own calendar in your Google account and keep it in sync.',
    actionLabel: 'Connect Google',
    href: '/google',
    permission: 'calendar:write',
    skippable: true,
    facts: [GOOGLE_CONNECTED_FACT],
    evaluate: (facts) => ({ status: facts[GOOGLE_CONNECTED_FACT] === true ? 'done' : 'todo' }),
  },
];

/** Registers the platform's facts and the steps that fit `enabled`, then the app's. */
export function registerOnboardingManifest(enabled: EnabledSlices): void {
  registerOnboardingFact(...PLATFORM_ONBOARDING_FACTS);
  registerOnboardingStep(...PLATFORM_ONBOARDING_STEPS.filter((step) => {
    const owner = STEP_OWNER[step.id];
    return owner === undefined || enabled.has(owner);
  }));
  registerOnboardingFact(...APP_ONBOARDING_FACTS);
  registerOnboardingStep(...APP_ONBOARDING_STEPS);
}
