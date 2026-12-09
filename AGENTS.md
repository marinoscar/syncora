# AGENTS.md

Shared rules for AI assistants working on this app (loaded by OpenCode, and by Claude Code through `CLAUDE.md`). Start at [README.md](README.md).

## What this repository is

An app on the published `@marinoscar/platform-*` packages, started from the platform starter. Stack: React 19 + MUI (web), NestJS 11 on Fastify + Prisma 7 + zod (API), PostgreSQL 16, the platform CLI, nginx same-origin, Docker Compose, Node 24.

## Syncora in one paragraph

Syncora is a privacy-first, self-hosted personal data synchronization platform ([VISION.md](VISION.md)). v1 (epic #1) syncs selected Outlook Desktop calendar events one-way into a user-authorised Google Calendar: a connector (the CLI today, the Windows PowerShell connector next) submits filtered, bounded snapshots to the REST API with a personal access token; the server reconciles them and pushes Syncora-managed events to Google. AI assistants read the synchronized calendar through the MCP server (`POST /api/mcp`), off by default.

## MANDATORY: Issue-driven development

All work is tracked in GitHub issues in `marinoscar/syncora`. Titles use `[EPIC Exx]` / `[Exx.n]`; children are native sub-issues of their epic.

- **Find first**, reuse a matching issue; otherwise create one sized to the work (Phase/Parent/Sequence/Prerequisites header, Objective, Implementation contract, Acceptance criteria checkboxes). Ask before creating a new epic.
- **Respect prerequisites.** Do not start an issue whose prerequisites are open.
- **Update the issue** with what changed, the exact commands run and their real output; tick only the criteria actually met. Never claim a test passed that you did not run.
- **One issue, one branch, one PR to `main`** with `Fixes #<n>` and `Relates to #<epic>`; squash-merge when checks pass. Never push to `main` directly.
- **Report status** as a table: Issue # | Issue Name | PR | Status.

## MANDATORY: Privacy invariants (VISION §4, §7)

- **The privacy boundary is the connector.** The snapshot schema (`packages/shared/src/snapshot.ts`) is strict: unknown fields (attendees, organizer, body, attachments, conferencing data) are rejected, never stored.
- **The server re-applies the source's field policy before storing** (defence in depth): a subject or location the policy excludes is never written.
- **Event content never enters a log, a span, a metric label, an audit event, a job payload or an error message.** Only ids, counts and codes.
- **Deletion safety:** an event is deleted only after a `complete` snapshot whose window contains it. An incomplete or failed snapshot, or an event leaving the window, never deletes.
- **Syncora only touches the destination events it created** (marked `extendedProperties.private.syncora`). User-created events are never read for content, changed or deleted.
- **Google tokens** live only in the encrypted per-user credential store; they never reach a response, a log, the MCP server or a worker node. Calendar jobs are server-only.
- **MCP is off by default and never returns a secret or a field excluded by policy.** Every tool is one entry in `apps/api/src/mcp/mcp.tools.ts` with `title`, `scope`, `effect` and `openWorld`; a tool name is permanent; the manifest snapshot test pins them.

## MANDATORY: never edit platform code here

The platform lives in `node_modules/@marinoscar/platform-*`. Never edit, patch, copy or vendor it, and never add `patch-package`, `npm link` or a `file:`/`workspace:` dependency on it: an app that edits its copy drifts from every other app, and `npm link` breaks the single-instance packages (Nest, React, MUI, zod). **Change it in the platform repository instead:** when a seam is missing, file a seam request with the platform's template (`https://github.com/marinoscar/EnterpriseAppBase/issues/new?template=seam_request.yml`), and work around it in this app's own code until the release that adds it.

Generated files are never hand-edited either: `apps/api/prisma/schema/` (`npm run db:compose`), the installed platform migrations recorded in `apps/api/prisma/platform.lock` (`npm run db:sync`), and the platform files under `infra/` recorded in `infra/platform-infra.lock.json` (`npm run platform:infra:sync`). `npm run platform:check` fails on any edit. Your own changes to the stack are overlays: `infra/compose/app.*.compose.yml`, `infra/compose/app.env.example`, `infra/nginx/app.d/`.

## Where things are

| What | Where |
|---|---|
| The platform's composition (every `forRoot()`, the host-port adapters, the seeded permissions) | `apps/api/src/platform/` |
| Which optional platform slices are mounted (storage, email, notifications, sharing, AI, backup, exports, onboarding, Android, telemetry, software update) | `packages/shared/slices.json` `enabled` (read by the API and the web app); a slice is `apps/api/src/platform/<id>/` plus `apps/web/src/slices/<id>.tsx`; README, "Optional slices" |
| The sample feature (model, permission, settings namespace, job, Doctor check) | `apps/api/src/notes/`, `apps/api/prisma/fragments/notes.prisma` (the sharing slice's sample record: `apps/api/src/platform/sharing/documents/`, `prisma/fragments/documents.prisma`) |
| The routes and the two settings registries | `apps/web/src/App.tsx`, `apps/web/src/config/` (the core's cards; an optional slice's cards and routes are in `apps/web/src/slices/<id>.tsx`) |
| The CLI composition | `apps/cli/src/app.ts` |
| The identity (name, repository, CLI name, colours) | `packages/shared/identity.json`; rename with `scripts/rename.mjs` |
| Each package's documentation and extension-point catalog | [platform-api](https://github.com/marinoscar/EnterpriseAppBase/tree/main/packages/platform-api/src) (one README per slice), [platform-web](https://github.com/marinoscar/EnterpriseAppBase/tree/main/packages/platform-web/src), [platform-contract](https://github.com/marinoscar/EnterpriseAppBase/tree/main/packages/platform-contract), [platform-db](https://github.com/marinoscar/EnterpriseAppBase/blob/main/packages/platform-db/README.md), [platform-cli](https://github.com/marinoscar/EnterpriseAppBase/blob/main/packages/platform-cli/README.md), [platform-infra](https://github.com/marinoscar/EnterpriseAppBase/blob/main/packages/platform-infra/README.md) |

README, "Add your first feature" is the recipe for a model, permission, settings card, job and Doctor check, copying `apps/api/src/notes/`.

## Working with a small context window

- Read package READMEs by section: `grep -n '^#' <file>` for headings, then read with `offset`/`limit`.
- Locate code with `grep -rn` before opening a file; read only the files a task names plus their direct neighbours.
- Use one subagent at a time and hand it the section to read, not the whole document.

## Platform invariants this app must still respect

The packages enforce these in their own code; your code must not undo them. `apps/api/test/conformance.spec.ts` (`runPlatformConformance()`) checks the first, third and fourth on every `npm test`.

1. **Every long-running activity is a queue job.** Anything that outlives the request or cron tick that started it is a registered `JobHandler` enqueued through `JobsService`. A `@Cron` only decides whether work is due and enqueues it (`enqueueHousekeepingJob`); a detached `void this.work()` or an `@OnEvent` that does I/O is a violation. A job declares `profile: { maxRuntimeMs, maxAttempts }` or takes the default. A job `type` string is permanent once jobs of it exist.
2. **AI.** Never import a provider SDK, never call AI from the browser, and never broker a key to a worker node: use the AI slice's `AiService.forUser(...)` server-side. AI jobs are server-only.
3. **Settings UI Pattern.** Every settings page is a card APPENDED to `apps/web/src/config/adminSections.tsx` or `userSettingsSections.tsx` (an optional slice declares its cards in `apps/web/src/slices/<id>.tsx`, composed into them, the Danger Zone staying last), rendered by the packaged `SettingsHub`; its `permission` is the exact string the API route enforces; a settings page is never a new tab on another page.
4. **Security by default.** Every route declares `@Auth()` (or a deliberate `@Public()`): there is no global guard. Validate every input with zod. A model with a foreign key to `User` is registered in the user-owned data registry with its purge and export policy, and read through `PrismaService.forUser(...)`.
5. **`notify()` after the commit.** A notification is sent after the triggering write commits, outside any `$transaction`.
6. **Environment variables.** Deployment secrets only (`infra/compose/.env.example` is generated: an app variable goes in `infra/compose/app.env.example`, then `npm run platform:infra:sync`). Storage, AI, SMTP and Web Push are configured at runtime in the admin UI and never get an environment variable. **Never add a commented `# KEY=value` line** to an `.env.example`: the CLI's env parser reads it as a declared variable and its conformance test fails.
7. **Migrations.** The platform's migrations are installed by `npm run db:sync` and never edited; yours are authored with `npm run prisma:migrate:dev` after them. The API never migrates on startup.

## Key commands

```bash
npm run setup                          # build the CLI and write infra/compose/.env
npm run platform:check                 # migrations, composed schema and infra fragments equal the packages'
npm run typecheck                      # all three workspaces (or --workspace=api|web|cli)
npm test                               # API (with runPlatformConformance), web and CLI
npm run test:db --workspace=api        # real-Postgres tier (*.db.spec.ts)
npm run test:run --workspace=web       # Vitest, single run
npm run build
cd apps/api && npm run db:compose      # after editing a fragment in apps/api/prisma/fragments/; then prisma:generate
```

Run the dev stack with the Compose commands in README, "Run it". Use the `npm run prisma:*` scripts, never bare `npx prisma`.

## MANDATORY: Bump the version with every shipped change

The version is how the owner tells, from `syncora --version`, the About page or the software-update page, that a server or a CLI has a change. A change that reaches a user without a new version looks like it was never deployed.

- **When:** every PR that changes what a user runs. That includes:
  - the CLI: a command, an option, output or a fix;
  - the API or the web app;
  - a platform package update (`@marinoscar/platform-*`);
  - `install.sh`;
  - the deploy files under `infra/`.

  A PR that only changes docs, tests or CI does not bump.
- **How:** Semantic Versioning. A **patch** for a fix or a dependency update, a **minor** for a new command, option, page, route or MCP tool. Pre-1.0, a breaking change is also a minor. Set the same version, in the same PR as the change, in all six manifests:
  - the root `package.json`;
  - `apps/api`, `apps/web` and `apps/cli`;
  - `packages/contract` and `packages/shared`.

  Then run `npm install` so `package-lock.json` follows.
- **CHANGELOG:** add an entry under the new version in `CHANGELOG.md`, with what changed for the user and the issue numbers.
- **Check:** `node apps/cli/dist/cli.js --version` (after `npm run build --workspace=cli`) prints the new version. Put that line in the PR body.

## Commits

Conventional Commits (`<type>(<scope>): <summary>`), small and single-purpose, a behaviour change with its tests. Reference the issue in the PR. Pushes and PRs follow "Issue-driven development" above.
