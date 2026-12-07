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
2. Register a lightweight Windows connector with the service.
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
    O[Microsoft Outlook Desktop] --> A[Windows connector]
    A <--> L[(Local SQLite state)]
    A -->|Authorized HTTPS API / filtered changes| B[Syncora API]
    W[Management web application] --> B
    B <--> D[(Syncora data store)]
    B --> S[Calendar synchronization engine]
    S -->|OAuth / Google Calendar API| G[Google Calendar]
    B -. Future controlled interface .-> M[MCP server]
    M -. Authorized access .-> I[AI assistants]
```

### Windows connector

A small, read-only source connector will run in the authorized Windows user context. PowerShell with Outlook COM automation and Python with Windows COM bindings are initial implementation candidates for Classic Outlook. The preferred runtime will be selected through a technical spike that validates compatibility, packaging, scheduling, and reliability. New Outlook compatibility is not assumed.

The connector should:

- Read only explicitly selected calendars through supported interfaces.
- Apply the field allowlist and privacy transformations locally.
- Maintain minimal SQLite state with opaque identifiers, fingerprints, and pending changes.
- Detect additions, modifications, cancellations, and confirmed deletions.
- Push authenticated batches over HTTPS and retry safely after temporary failures.
- Use a configurable schedule and support manual runs.
- Avoid inbound network listeners and unnecessary elevated privileges.
- Exclude event content and secrets from diagnostic logs.

### Syncora service

The self-hosted backend will provide connector registration, authentication, versioned REST endpoints, normalized event storage, synchronization orchestration, and audit metadata. It will maintain source-to-destination event mappings and separate provider adapters from core domain logic.

The web application will manage connector status, Google OAuth authorization, destination selection, field-level privacy policies, schedules, retention, manual runs, and synchronization diagnostics.

### Google Calendar adapter

The destination adapter will create, update, and delete only Syncora-managed events in the selected calendar, using the minimum practical OAuth permissions. It will preserve user-created events and handle revoked access, rate limits, and temporary API failures without data loss.

## 6. Synchronization semantics

- Start with a configurable rolling calendar window rather than unlimited historical replication.
- Use stable opaque identifiers, including recurrence-instance identity where necessary, plus content fingerprints for change detection.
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
| 0 — Feasibility | Validate Outlook access, runtime choice, event identity, and Google Calendar mappings with authorized test data. |
| 1 — Calendar MVP | Windows connector, SQLite change tracking, secure REST ingestion, web configuration, Google OAuth, one-way synchronization, and privacy controls. |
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
- Tests cover field filtering, private events, time zones, recurrence, deletion safety, and retry behavior.

## 12. Non-goals for the MVP

- Email synchronization or mailbox replication.
- Transfer of invitation participants, message bodies, attachments, or conferencing credentials.
- Bidirectional synchronization or editing Outlook events from Google Calendar.
- Support for every calendar provider or Outlook client variant.
- AI-powered processing, autonomous scheduling, or general-purpose MCP access.
- A hosted multi-tenant SaaS platform.

## 13. Open technical decisions

The implementation language for the connector, server framework, database engine, deployment topology, default synchronization window, and exact availability mapping remain subject to feasibility testing and architecture decisions. SQLite is the proposed local state store; other technology selections are intentionally not locked in by this vision.

---

Syncora starts by solving one practical problem well: keeping selected calendar information synchronized privately and reliably. Its architecture should make future integrations possible without compromising that focus or expanding access by default.
