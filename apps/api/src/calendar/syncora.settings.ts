import { registerSystemSettingsNamespaces, type SystemSettingsNamespace } from '@marinoscar/platform-api/settings';
import { z } from 'zod';

/** The `syncora` namespace of the system settings document (Admin, `system_settings:write`). */
export const syncoraSettingsSchema = z.object({
  /**
   * The MCP server (`POST /api/mcp`). Off by default (VISION §9): an
   * administrator turns it on before any assistant can connect.
   */
  mcpEnabled: z.boolean(),
  /** Pause every scheduled push to Google, deployment-wide (snapshots are still accepted). */
  pushPaused: z.boolean(),
});
export type SyncoraSettings = z.infer<typeof syncoraSettingsSchema>;
export const syncoraSettingsPatchSchema = syncoraSettingsSchema.partial();

export const SYNCORA_DEFAULT_SETTINGS: SyncoraSettings = { mcpEnabled: false, pushPaused: false };

/**
 * Registered before `SettingsModule.forRoot()` composes the request bodies
 * (src/platform/platform.ts imports this file first).
 */
export const SYNCORA_SYSTEM_SETTINGS = {
  key: 'syncora',
  description: 'Syncora: the MCP server switch and the deployment-wide push pause.',
  storedSchema: syncoraSettingsSchema,
  patchSchema: syncoraSettingsPatchSchema,
  putSchema: syncoraSettingsSchema,
  wirePatchSchema: syncoraSettingsPatchSchema,
  responseSchema: syncoraSettingsSchema,
  defaults: SYNCORA_DEFAULT_SETTINGS,
  requiredOnPut: false,
  merge: (current, patch) => ({
    mcpEnabled: patch?.mcpEnabled ?? current.mcpEnabled,
    pushPaused: patch?.pushPaused ?? current.pushPaused,
  }),
} satisfies SystemSettingsNamespace<'syncora', SyncoraSettings, Partial<SyncoraSettings>>;

registerSystemSettingsNamespaces([SYNCORA_SYSTEM_SETTINGS as SystemSettingsNamespace]);

declare module '@marinoscar/platform-api/settings' {
  interface SystemSettingsNamespaces {
    syncora: SyncoraSettings;
  }
}
