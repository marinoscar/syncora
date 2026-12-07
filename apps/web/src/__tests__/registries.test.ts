import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

import { dangerZoneLastViolations } from '@marinoscar/platform-web/user-data/headless';

import { ADMIN_SECTIONS } from '../config/adminSections';
import { NAVIGATION } from '../config/navigation';
import { USER_SETTINGS_SECTIONS } from '../config/userSettingsSections';
import { sliceRoutes } from '../slices/manifest';

// The Settings UI Pattern, as tests: every card is reachable (App.tsx has its
// route) and the app's own card declares the exact permission its API route
// enforces. The packaged cards are checked by the platform's own suites.
const read = (relative: string) => readFileSync(fileURLToPath(new URL(relative, import.meta.url)), 'utf8');
const appSource = read('../App.tsx');
// Every path the app routes: the core's literal routes in App.tsx and the enabled slices' (src/slices/<id>.tsx).
const routedPaths = new Set([...[...appSource.matchAll(/path="([^"]+)"/g)].map((match) => match[1]!), ...sliceRoutes.map((route) => route.path)]);
const cards = [...ADMIN_SECTIONS, ...USER_SETTINGS_SECTIONS].flatMap((section) => section.cards);

describe('settings registries', () => {
  it('give every card a unique path', () => {
    const paths = cards.map((card) => card.path);
    expect(paths.every(Boolean)).toBe(true);
    expect(new Set(paths).size).toBe(paths.length);
  });

  it.each(cards.map((card) => [card.path!]))('route %s exists (App.tsx or an enabled slice)', (path) => {
    expect(routedPaths.has(path.replace(/^\//, ''))).toBe(true);
  });

  it('keep the Danger Zone group last in both hubs', () => {
    expect(dangerZoneLastViolations(ADMIN_SECTIONS, '/admin/settings/factory-reset')).toEqual([]);
    expect(dangerZoneLastViolations(USER_SETTINGS_SECTIONS, '/settings/danger-zone')).toEqual([]);
  });

  it('gate the sources card with the permission GET /api/sources enforces', () => {
    const controller = read('../../../api/src/calendar/sources.controller.ts');
    const permissions = read('../../../api/src/calendar/calendar.permissions.ts');
    const listRoute = /@Get\(\)\s*\n\s*@Auth\(\{ permissions: \[([A-Z_]+)\] \}\)/.exec(controller);
    const constant = new RegExp(`${listRoute?.[1]} = CALENDAR_PERMISSIONS\\.(\\w+)\\.id`).exec(permissions)?.[1];
    const id = new RegExp(`${constant}: \\{\\s*id: '([^']+)'`).exec(permissions)?.[1];
    const card = cards.find((c) => c.path === '/sources');
    expect(id).toBe('calendar:read');
    expect(card?.permission).toBe(id);
  });

  it('gate the Google card with the permission GET /api/google enforces', () => {
    const controller = read('../../../api/src/calendar/google/google.controller.ts');
    expect(/@Get\('google'\)\s*\n\s*@Auth\(\{ permissions: \[CALENDAR_READ\] \}\)/.test(controller)).toBe(true);
    const calendar = USER_SETTINGS_SECTIONS.find((section) => section.label === 'Calendar');
    // Appended after Calendar sources.
    expect(calendar?.cards.map((c) => c.path)).toEqual(['/sources', '/google']);
    expect(cards.find((c) => c.path === '/google')?.permission).toBe('calendar:read');
  });

  it('gate the Syncora admin card with the permission GET /api/system-settings enforces', () => {
    expect(cards.find((c) => c.path === '/admin/settings/syncora')?.permission).toBe('system_settings:read');
  });
});

// The shell's navigation (the rail, the bottom bar, the user menu) reaches the
// same routes, behind the same permissions, as the cards.
describe('shell navigation', () => {
  it.each(NAVIGATION.destinations.filter((d) => d.path !== '/').map((d) => [d.path]))('destination %s has a route', (path) => {
    expect(routedPaths.has(path.replace(/^\//, ''))).toBe(true);
  });

  it('gate the Sources destination with its card\'s permission', () => {
    const destination = NAVIGATION.destinations.find((d) => d.key === 'sources');
    expect(destination?.permission).toBe(cards.find((c) => c.path === '/sources')?.permission);
  });

  it('fit the bottom bar (four destinations at most)', () => {
    expect(NAVIGATION.destinations.length).toBeLessThanOrEqual(4);
  });
});
