# Syncora — Product Vision

> Your data. Your connections. Your control.

## 1. Vision

Syncora is a privacy-first, self-hosted personal data synchronization and interoperability platform. Its purpose is to connect applications through authorized integrations, synchronize only selected information, and make that information available through controlled APIs and, eventually, the Model Context Protocol (MCP).

The first implementation focuses exclusively on calendar synchronization from Microsoft Outlook Desktop to Google Calendar. Calendar synchronization is the first capability of Syncora, not the boundary of its long-term vision.

## 2. Mission

Enable individuals to maintain a unified view of their schedules without replicating entire accounts or unnecessarily transferring sensitive information. Users should be able to decide what information is collected, where it is stored, where it is synchronized, and which applications or assistants can access it.

## 3. Product principles

- **Privacy by design:** Apply an explicit field allowlist at the source before transmission.
- **Data minimization:** Collect only information needed for an enabled capability.
- **User control:** Make synchronization, field selection, retention, and access configurable.
- **Authorized interoperability:** Use supported interfaces and authorized accounts; respect source and destination policies and access controls.
- **Self-hosted and API-first:** Provide a deployable service with documented, versioned interfaces.
- **Extensibility:** Keep provider-specific logic separate from synchronization and access-control logic.
- **Reliability:** Make synchronization repeatable, observable, and resilient to interruptions.
- **Secure by default:** Use least privilege, encrypted transport, protected credentials, and explicit authorization for external access.

## 4. Initial capability: Calendar synchronization

The MVP will provide one-way synchronization from Microsoft Outlook Desktop on Windows into a user-authorized Google Calendar account. Outlook remains the authoritative source for synchronized events.

### User experience

1. Deploy the Syncora service and open its web application.
2. Download the versioned, portable Windows PowerShell connector ZIP from the web application, extract it, and run its setup script in an authorized standard-user session. Pair the connector with the service using a short-lived enrollment code.
3. Select an authorized Outlook calendar and configure the permitted fields.
4. Connect a Google account through OAuth 2.0 and choose a destination calendar.
5. Preview the information that will be synchronized.
6. Enable a scheduled synchronization, initially targeting two or three runs per day, with a manual sync option.
7. Monitor synchronization health, last successful run, and event counts from the web application.
8. Pause, disconnect, or remove synchronized data when desired.

A dedicated destination calendar, provisionally named **Syncora — Outlook**, is recommended to distinguish synchronized events from native events. A source marker and internal event mapping will identify Syncora-managed records without exposing account addresses.

### Calendar data contract

| Field | Purpose | Proposed default |
| --- | --- | --- |
| Subject | Event title | Generic title; actual subject opt-in |
| Start and end | Scheduling and duration | Included |
| Time zone and all-day indicator | Correct calendar representation | Included |
| Location | Optional event location | Opt-in |
| Availability | Free, busy, tentative, out of office, working elsewhere, or unknown | Included |
| Opaque source event identifier | Change tracking and deduplication | Internal only |
| Source identifier and sync metadata | Provenance and reconciliation | Internal only |

Duration is derived from start and end times rather than maintained as an independent authoritative value.

Subject and location can themselves contain sensitive information. The connector should provide independent controls to omit, redact, or replace these fields before sending data. Private events should default to availability-only representation. Location filtering should avoid copying meeting links or contact details.

The MVP must not collect or transfer attendee or organizer email addresses, participant lists, meeting bodies, attachments, conferencing credentials, or invitation content. No invitations or notifications should be sent to original participants. Google account identity and OAuth credentials required for authentication are separate from synchronized event payloads and must be protected accordingly.

Outlook availability values should be retained in the normalized model and mapped to the supported Google Calendar representation. Exact semantic parity is not assumed; unsupported distinctions may require safe fallback mappings.

## 5. Conceptual architecture

```mermaid
flowchart TD
    O[Classic Microsoft Outlook Desktop] --> A[Windows PowerShell 5.1 connector]
    T[Windows Task Scheduler] --> A
    A <--> L[(Local configuration and run status)]
    A -->|Authorized HTTPS API / filtered snapshots| B[Syncora API]
    W[Management web application] --> B
    B <--> D[(Syncora data store)]
    B --> S[Calendar synchronization engine]
    S -->|OAuth / Google Calendar API| G[Google Calendar]
    B -. Future controlled interface .-> M[MCP server]
    M -. Authorized access .-> I[AI assistants]
```

### Windows connector

The initial Windows 11 connector will be implemented using the inbox Windows PowerShell 5.1 runtime and the Classic Outlook COM Object Model. It will be a lightweight, read-only, run-and-exit application operating in the authorized signed-in user's context. New Outlook is not supported by this COM-based implementation. Availability of the required runtime, COM interfaces, scheduling and data-transfer permissions must be validated before deployment.

#### Native, dependency-free implementation

| Concern | MVP approach |
| --- | --- |
| Runtime | Windows PowerShell 5.1 |
| Outlook access | Native COM automation against Classic Outlook |
| API transport | Invoke-RestMethod over HTTPS |
| Serialization | ConvertTo-Json and ConvertFrom-Json |
| Configuration and run status | Small local JSON files |
| Credential storage | Windows DPAPI, scoped to the current user |
| Scheduling | Windows Task Scheduler |
| Logging | Content-free operational logs |
| Packaging | Versioned ZIP with inspectable scripts; signed releases where applicable |

The MVP will not require Node.js, Python, a separate .NET runtime, third-party PowerShell modules, a custom executable or DLL, MSI installation, a Windows service, or a local database. The goal is a portable per-user deployment without administrative privileges where permitted, not a mechanism for bypassing application controls.

#### Portable deployment and lifecycle

The management web application should offer a connector download and enrollment workflow. The package should contain a setup script, synchronization entry point, modular Outlook/privacy/API scripts, status and uninstall scripts, configuration template, and documentation. Setup will validate prerequisites, enroll the connector, protect its credential, and register the named scheduled task if authorized. Use a stable per-user application directory and versioned releases; provide manual synchronization, diagnostics, and clean removal.

Schedule two or three runs per day (every eight hours by default), optionally at logon, with bounded execution time, no overlapping runs, and appropriate retry handling. Run in the signed-in user's session without elevated privileges. Do not use SYSTEM, a service, or a non-interactive Office automation session as a substitute for the interactive user context.

#### Non-disruptive execution

Routine synchronization should avoid interrupting the user with a terminal window or requiring input. Evaluate PowerShell's documented window-style and non-interactive options in an authorized scheduled-task feasibility test using synthetic calendar data. The PowerShell console may briefly appear before window-style settings take effect; fully console-free execution is not guaranteed by the native script approach. Validate behavior both in an active session and with the screen locked. Keep the scheduled task identifiable and operational status visible; the task's Hidden setting is not a window-management mechanism. If the native approach cannot satisfy the usability requirement, evaluate an approved, signed GUI-subsystem launcher as a separate future decision. Do not rely on deprecated script-host wrappers, change execution policies, or weaken endpoint controls.

#### Synchronization responsibilities

- Read only explicitly selected calendars through supported interfaces.
- Apply the field allowlist and privacy transformations locally, before serialization or transmission.
- Produce a complete filtered snapshot for a configurable bounded calendar window, with opaque source identifiers and completeness metadata.
- Submit the snapshot to the authenticated HTTPS API and record the outcome; do not store calendar payloads locally by default.
- Keep only minimal local configuration, protected credentials and execution status. Delegate event fingerprinting, change detection, destination mappings, deletion reconciliation and durable synchronization state to the server.
- Retry safely after temporary failures without treating an incomplete or failed scan as a deletion signal.
- Avoid inbound network listeners, permanent background processes and unnecessary elevated privileges.
- Exclude event content and secrets from diagnostic logs.

### Syncora service

The self-hosted backend will provide connector registration, authentication, versioned REST endpoints, normalized event storage, synchronization orchestration, and audit metadata. It will reconcile complete, bounded snapshots against durable server-side state, calculate event fingerprints, detect additions, updates and confirmed deletions, maintain source-to-destination event mappings, and separate provider adapters from core domain logic.

The web application will manage connector status, Google OAuth authorization, destination selection, field-level privacy policies, schedules, retention, manual runs, and synchronization diagnostics.

### Google Calendar adapter

The destination adapter will create, update, and delete only Syncora-managed events in the selected calendar, using the minimum practical OAuth permissions. It will preserve user-created events and handle revoked access, rate limits, and temporary API failures without data loss.

## 6. Synchronization semantics

- Start with a configurable rolling calendar window rather than unlimited historical replication.
- Use stable opaque identifiers, including recurrence-instance identity where necessary, plus server-side content fingerprints for change detection. Include the source scope, scan window and completeness status in the snapshot contract.
- Support recurring meetings, recurrence exceptions, cancellations, all-day events, time zones, and daylight-saving transitions.
- Use idempotent upserts and durable acknowledgments so retries do not create duplicates.
- Confirm deletions only after a successful authoritative scan of the relevant scope; incomplete reads, unavailable clients, and events leaving the configured window must not be mistaken for deletions.
- Reconcile destination mappings periodically and avoid modifying unrelated events.
- Treat the source as authoritative for managed fields; bidirectional synchronization and conflict resolution are deferred.
- Display the last successful synchronization and clearly indicate stale data when the connector is offline.

## 7. Privacy and security

The privacy boundary begins at the source connector, not at the server. Data excluded by policy must never enter outgoing payloads, persistent queues, logs, or telemetry.

Use scoped and revocable connector credentials, HTTPS, encrypted sensitive storage, secure OAuth token handling, authentication for the management interface, configurable retention, and content-free operational logging. Validate incoming payloads against strict schemas and reject unexpected fields. Support credential revocation, data deletion, and auditing of access and synchronization activity.

Only synchronize information that the user is authorized to transfer and store in the selected destination. Syncora does not replace the permissions or policies of connected applications.

## 8. Long-term extensibility

Once calendar synchronization is reliable, Syncora may expand to additional calendar providers and other personal information domains, such as tasks, notes, contacts, or selected document metadata.

Future capabilities should use independent connector and domain interfaces, explicit data contracts, and separate permission grants. Adding an integration must not implicitly authorize access to other data. Avoid building a generic integration framework prematurely; extract reusable components as real requirements emerge.

## 9. Future MCP integration

Syncora may eventually provide an authenticated MCP server that exposes selected, normalized personal information to authorized AI assistants.

Potential calendar tools include:

- List upcoming events within an authorized date range.
- Retrieve availability and identify free time windows.
- Search permitted event subjects or locations.
- Report calendar freshness and synchronization status.

MCP access should be disabled by default, read-only initially, and governed by per-client authorization, field-level policies, scoped queries, revocation, and auditability. The MCP layer must never expose raw source credentials or fields excluded by synchronization policy. Write capabilities, if introduced later, require explicit authorization and separate safeguards.

The calendar MVP does not require an MCP server.

## 10. Delivery roadmap

| Phase | Outcome |
| --- | --- |
| 0 — Feasibility | Validate Windows PowerShell 5.1, Classic Outlook COM access, portable deployment, scheduled execution and console behavior, event identity, and Google Calendar mappings with authorized test data. |
| 1 — Calendar MVP | Portable PowerShell Windows connector, protected local configuration, secure REST snapshot ingestion, server-side change tracking, web configuration, Google OAuth, one-way synchronization, and privacy controls. |
| 2 — Hardening | Recurrence and reconciliation coverage, reliable retries, deployment documentation, auditability, and operational visibility. |
| 3 — MCP | Optional authenticated, read-only calendar tools and granular access controls. |
| 4 — Expansion | Additional providers and personal data domains based on demonstrated needs. |

## 11. MVP success criteria

- Authorized Outlook events appear in the selected Google calendar with correct times and availability representation.
- Explicitly enabled subjects and locations are synchronized while excluded fields never leave the connector.
- Updates and confirmed deletions propagate without duplicates or unrelated destination changes.
- Interrupted runs recover safely and show accurate freshness information.
- Users can configure, preview, pause, and revoke synchronization through the management interface.
- A self-hosted deployment can be configured without exposing secrets in source control.
- The Windows connector can be deployed from a ZIP with no additional runtime or third-party dependencies on a compatible, authorized Windows 11 installation, and scheduled runs have validated, documented window behavior.
- Tests cover field filtering, private events, time zones, recurrence, deletion safety, and retry behavior.

## 12. Non-goals for the MVP

- Email synchronization or mailbox replication.
- Transfer of invitation participants, message bodies, attachments, or conferencing credentials.
- Bidirectional synchronization or editing Outlook events from Google Calendar.
- Support for every calendar provider or Outlook client variant.
- AI-powered processing, autonomous scheduling, or general-purpose MCP access.
- A hosted multi-tenant SaaS platform.

## 13. Open technical decisions

Windows PowerShell 5.1 is the selected initial connector runtime. Portable ZIP distribution, minimal local JSON state, DPAPI-protected credentials and server-side snapshot reconciliation are the MVP direction. The server framework, server database engine, deployment topology, default synchronization window, exact availability mapping and any future console-free launcher remain subject to feasibility testing and architecture decisions. SQLite is not required on the Windows connector for the MVP.

---

Syncora starts by solving one practical problem well: keeping selected calendar information synchronized privately and reliably. Its architecture should make future integrations possible without compromising that focus or expanding access by default.
