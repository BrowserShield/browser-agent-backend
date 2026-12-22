# Spec Delta

## Purpose

Defines BrowserShield's bounded AI investigation capability: a super agent and an investigation specialist exposed over A2A, durable investigation records with evidence snapshots, low queue execution and analyst natural-language queries. The agents explain and cite recorded evidence; they never change a decision or rule.

## ADDED Requirements

### Requirement: Isolated agent package with bounded authority

The backend SHALL keep all Google ADK Go and A2A code in `internal/agents`, depending on service or repository ports rather than concrete storage. Agent tools SHALL be read-only for evidence and SHALL have no path to create, change, expire, or delete a decision or rule. Stored AI output SHALL remain explanation fields only, and collection, scoring, and rule evaluation SHALL NOT depend on the agent runtime.

#### Scenario: Agent run cannot change decisions or rules

- **WHEN** the investigation agent runs against a stored evidence snapshot
- **THEN** every tool it can call reads evidence only, and no decision or rule write occurs

#### Scenario: Agent runtime unavailable

- **WHEN** the model service or agent runtime is unavailable
- **THEN** collection, scoring, and rule evaluation continue unaffected

### Requirement: Super agent A2A endpoint

The system SHALL expose the super agent as an A2A v1.0 server at `/a2a/super` and serve its public agent card at `/a2a/super/.well-known/agent-card.json`. JSON RPC calls SHALL require a bearer token, `SendStreamingMessage` SHALL return SSE JSON RPC frames carrying A2A events, and A2A task state SHALL live in memory. The card SHALL declare streaming support, JSON RPC binding, and the bearer scheme.

#### Scenario: Agent card is readable without a token

- **WHEN** a client sends `GET /a2a/super/.well-known/agent-card.json`
- **THEN** the system returns the super agent card with streaming enabled and the `/a2a/super` JSON RPC interface

#### Scenario: Unauthenticated RPC call is rejected

- **WHEN** a client sends a JSON RPC request to `/a2a/super` without a valid bearer token
- **THEN** the system rejects it with HTTP 401 and executes no agent

#### Scenario: Streaming call returns SSE

- **WHEN** an authenticated client sends a `SendStreamingMessage` JSON RPC request to `/a2a/super`
- **THEN** the response has `text/event-stream` content type and each data frame is a JSON RPC response carrying an A2A task or status event

### Requirement: Investigation agent A2A endpoint

The system SHALL expose the investigation agent on its own A2A v1.0 path at `/a2a/investigation`, with its card at `/a2a/investigation/.well-known/agent-card.json`. Both the card and the JSON RPC endpoint SHALL require the configured internal bearer token. The investigation agent SHALL read stored evidence only through its read-only tools.

#### Scenario: Internal card requires the internal token

- **WHEN** a caller requests `/a2a/investigation/.well-known/agent-card.json` without the internal bearer token
- **THEN** the system rejects the request with HTTP 401

#### Scenario: Investigation agent answers from stored evidence

- **WHEN** an authenticated caller asks the investigation agent about a stored investigation
- **THEN** the agent calls a read-only evidence tool and returns an answer grounded in that record

### Requirement: Super agent delegates over A2A

The super agent SHALL call the investigation agent over A2A using the configured internal URL and internal bearer token. It SHALL route every question about sessions, investigations, or evidence to the investigation agent and SHALL return only facts and citations produced by that agent; it SHALL NOT answer evidence questions itself.

#### Scenario: Evidence question is delegated

- **WHEN** a caller asks the super agent why a session was flagged
- **THEN** the super agent calls the investigation agent over A2A and returns the specialist answer

#### Scenario: Missing evidence is reported by the specialist

- **WHEN** a question names a session with no stored investigation
- **THEN** the investigation agent answers that evidence is missing and cites nothing, and the super agent relays that answer without inventing facts

### Requirement: Investigation record fields

The system SHALL store each investigation in a PostgreSQL `investigations` table with `id`, `session_id`, `requester`, `status`, a JSONB `evidence_snapshot`, `summary`, `explanation`, `recommendation`, `citations`, `model_id`, `failure_reason`, `created_at`, `started_at`, and `completed_at`. The table SHALL NOT store model prompts or raw model responses. `session_id` SHALL remain a UUID reference without a foreign key until a sessions table exists.

#### Scenario: Completed investigation stores result fields

- **WHEN** an investigation completes successfully
- **THEN** its row stores the session, requester, snapshot, summary, explanation, recommendation, citations, model ID, and timestamps, with no prompt or raw response column populated

#### Scenario: No prompt or response persistence

- **WHEN** a model call finishes or fails
- **THEN** the system does not persist the model prompt or raw model response

### Requirement: Evidence snapshot sections

The evidence snapshot SHALL be a JSON object with internal sections `schema_version`, `captured_at`, `signals`, `risk_indicators`, `rule_hits`, `similarity_result`, `session_anomalies`, and `decision`. It SHALL contain device-level signals only and SHALL NOT change after the investigation row is created.

#### Scenario: Snapshot is stored as supplied evidence

- **WHEN** an investigation is created with a valid evidence snapshot
- **THEN** the stored snapshot keeps all eight sections and is never rewritten by later status or result updates

#### Scenario: Invalid snapshot rejected

- **WHEN** a request supplies a snapshot that is not a JSON object or omits a required section
- **THEN** the system rejects the request with a 400 problem and creates no investigation

### Requirement: Investigation status and immutability constraints

An investigation status SHALL be `pending`, `running`, `completed`, or `failed`. The database SHALL enforce at most one open investigation (`pending` or `running`) per session, require result fields and `model_id` when `completed`, require `failure_reason` when `failed`, and reject changes to a terminal (`completed` or `failed`) row. Status SHALL only move forward from `pending` to `running` to a terminal state.

#### Scenario: Second open investigation is rejected

- **WHEN** a session already has a `pending` or `running` investigation and another open row is inserted
- **THEN** the database rejects the insert with a unique constraint violation

#### Scenario: Terminal row is immutable

- **WHEN** code tries to update a `completed` or `failed` investigation
- **THEN** the database rejects the change

### Requirement: Investigation request and idempotent enqueue

An authenticated admin caller or internal service SHALL request an investigation by supplying a session ID and evidence snapshot. The service SHALL insert a pending record with the requester from the auth context, enqueue a low queue asynq task whose task ID is the investigation ID, and return the existing open investigation when one already exists for that session. A pending sweep SHALL re-enqueue investigations left pending without a queued job.

#### Scenario: First request creates and queues

- **WHEN** a caller requests an investigation for a session with no open investigation
- **THEN** the service stores a `pending` row and enqueues one low queue task with the investigation ID as its task ID

#### Scenario: Repeat request returns existing investigation

- **WHEN** a caller requests another investigation for a session that already has an open investigation
- **THEN** the service returns the existing investigation and creates no second open row or second job

#### Scenario: Pending investigation without a job is recovered

- **WHEN** a pending investigation has no queued job because enqueue failed or the process stopped between insert and enqueue
- **THEN** the pending sweep re-enqueues a low queue task with that investigation ID

### Requirement: Investigation run validation and citations

The low queue worker SHALL run the investigation agent on the stored snapshot and store a summary, an explanation, a mitigation recommendation limited to step up verification, session termination, or monitoring, and citations naming rule ID, rule version, signal, and threshold from the snapshot. Output with invalid JSON, a missing field, an unsupported recommendation, or a citation to a rule absent from the snapshot SHALL NOT be stored.

#### Scenario: Valid result is completed and stored

- **WHEN** the model returns valid JSON with all required fields and citations that match snapshot rule hits
- **THEN** the worker stores the result and marks the investigation `completed`

#### Scenario: Invalid result is not stored

- **WHEN** the model returns invalid JSON, an unsupported recommendation, or a citation to a rule not present in the snapshot
- **THEN** the worker stores no partial result and treats the attempt as a failure

### Requirement: Retry and terminal failure behavior

Model errors, timeouts, and invalid output SHALL be retried with backoff up to a configured limit. After that limit the service SHALL mark the investigation `failed` with a stored reason, and reads SHALL report it as unavailable. A redelivered task for a terminal investigation SHALL have no effect. Agent failure SHALL NOT change any decision or block collection, scoring, or rules.

#### Scenario: Transient failure is retried

- **WHEN** the model service is down or returns an error before the retry limit
- **THEN** the low queue task retries with backoff and the investigation stays open

#### Scenario: Final failure marks investigation failed

- **WHEN** the last permitted attempt fails
- **THEN** the investigation is marked `failed` with `failure_reason`, reads report it as unavailable, and no decision changes

#### Scenario: Redelivered task is a no-op

- **WHEN** a task is delivered again after its investigation is `completed` or `failed`
- **THEN** the worker changes nothing

### Requirement: Admin investigation endpoints

The backend SHALL expose under `/api/v1/admin/investigations`: `POST /api/v1/admin/investigations` to request one from a snapshot, `GET /api/v1/admin/investigations` filtered by session and status, `GET /api/v1/admin/investigations/{id}`, and `POST /api/v1/admin/investigations/query`. All SHALL require the existing authenticated middleware; the exact admin role rule remains TBD-10. `requester` SHALL come from the auth context, never the request body.

#### Scenario: Unauthenticated admin call is rejected

- **WHEN** a caller requests any new admin investigation endpoint without valid authentication
- **THEN** the system rejects it with HTTP 401

#### Scenario: Requester comes from auth context

- **WHEN** an authenticated caller creates an investigation
- **THEN** the stored requester is the authenticated identity and any requester value in the request body is ignored

### Requirement: Analyst query JSON RPC sync and stream

`POST /api/v1/admin/investigations/query` SHALL accept A2A v1.0 JSON RPC 2.0 requests. `SendMessage` SHALL return one JSON RPC response. `SendStreamingMessage` SHALL return SSE frames whose data are JSON RPC responses carrying A2A events. The route SHALL forward the request to the super agent over A2A, support an optional session filter, search one or many stored investigations, and answer with citations.

#### Scenario: Synchronous query returns one JSON RPC response

- **WHEN** an authenticated caller posts a `SendMessage` JSON RPC request to the query route
- **THEN** the system returns one JSON RPC response containing the answer with citations

#### Scenario: Streaming query returns SSE JSON RPC frames

- **WHEN** an authenticated caller posts a `SendStreamingMessage` JSON RPC request to the query route
- **THEN** the system returns `text/event-stream` with data frames that are JSON RPC responses carrying A2A task or status events

#### Scenario: Query with no matching evidence

- **WHEN** a session filter matches no stored investigation
- **THEN** the agent answer says evidence is missing and cites nothing, and the route returns that answer rather than a 404 before calling the agent

### Requirement: Open Phase I decisions remain open

This change SHALL leave Phase I items TBD-6, TBD-7, TBD-10, TBD-11, and TBD-12 open and SHALL NOT fix numeric latency or throughput targets. New choices made by this change SHALL be recorded as new decisions with rationale, not as Phase I report findings.

#### Scenario: Unrelated TBDs are not silently fixed

- **WHEN** this change is reviewed against the Phase I TBD register
- **THEN** TBD-6, TBD-7, TBD-10, TBD-11, and TBD-12 still read as open, and ADK Go, A2A, model provider, and storage choices are labelled as new decisions
