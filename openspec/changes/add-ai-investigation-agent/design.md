# Design

## Context

See `proposal.md` for motivation. The backend is a single Go binary (Echo, pgx/PostgreSQL, go-redis, asynq) with manual constructor wiring in `cmd/browser-agent-backend`. There is no `internal/agents`, no LLM client, and no detection pipeline tables yet. `browser-agent-infra` already provisions one Azure AI Foundry chat deployment (no embedding deployment) and its app module passes `LLM_BASE_URL`, `LLM_API_KEY` and `LLM_MODEL`, while the backend config loader only reads `BOILERPLATE_` variables.

The Phase I report fixes the bounded AI invariants (Report §4.2.8, §4.3.6, FR7.3): the agent explains, summarises anomalies, advises mitigation and answers analyst questions but never decides. ADK Go, A2A, the super agent topology, the storage shape, and the admin wire format are new decisions made in this change; they are not report findings.

## Goals / Non-Goals

**Goals:**

- Isolate all ADK Go and A2A code inside `internal/agents` with a small, testable surface.
- Keep the agent output structurally unable to change a decision or rule.
- Provide startable super and investigation agents over A2A JSON RPC and SSE, plus the contracts needed for the rest of the slice.
- Record every open decision and keep Phase I TBDs honest.

**Non-Goals:**

- Building the detection pipeline, dashboard UI, or a production admin role model.
- Persisting A2A task state, prompts, or raw model responses.
- Running more than one specialist agent or calling arbitrary remote peers.

## Decisions

### 1. Package boundary and dependency direction

Put all ADK Go and A2A code in `internal/agents` with subpackages `super`, `investigation` and `a2a`. The package depends on narrow read-only interfaces for evidence and never imports a decision or rule writer. Top-level `agents.Runtime` builds both agents and exposes A2A endpoints as `net/http` handlers plus their paths; the Echo router can mount them later with `echo.WrapHandler` without importing ADK.

`investigation.Reader` is the read port for stored investigation records. The starter package defines the read model and tools; a repository adapter implements the port in a later task. The model client is constructed in `internal/agents` so ADK types do not leak into services or handlers.

Alternative considered: putting agents in `internal/service`. Rejected because it would mix ADK transport types with business services and make the bounded-AI boundary harder to test.

### 2. Libraries and versions

Pin `google.golang.org/adk/v2 v2.11.0` and `github.com/a2aproject/a2a-go/v2 v2.9.0`. ADK Go v2.11.0 implements the A2A server bridge (`server/adka2a/v2`), remote A2A agents (`agent/remoteagent/v2`), and A2A v1.0 in a2a-go v2.9.0. It requires Go 1.26.12, so the backend `go.mod` directive moves from 1.26.5 to 1.26.12. Go 1.27.2 is installed locally.

### 3. Agent topology, endpoints and auth

- **Super agent** (`super_agent`): LLM agent whose only tool is the remote A2A investigation agent wrapped with `agenttool.New(..., SkipSummarization: true)`. It is exposed at `/a2a/super` with a public card at `/a2a/super/.well-known/agent-card.json`. The card declares A2A v1.0 JSON RPC binding, streaming capability and bearer auth. JSON RPC calls require the configured super bearer token. Its instruction requires delegating every evidence question and returning only specialist facts and citations.
- **Investigation agent** (`investigation_agent`): LLM agent with read-only function tools `get_investigation` and `list_investigations` over `investigation.Reader`. It is exposed at `/a2a/investigation` with its card at `/a2a/investigation/.well-known/agent-card.json`. Both card and RPC require the internal bearer token.
- **Super to specialist**: `remoteagent.NewA2A` resolves the specialist from an inline card and attaches the internal bearer token through `auth.ProviderFunc` and `auth.BearerCredential`. Using an inline card avoids a startup fetch loop and lets a single binary host both agents while still taking a real A2A hop to the specialist.
- **Streaming and tasks**: `adka2a.NewExecutor` with `runner.Config` and `session.InMemoryService()`; `a2asrv.NewHandler(..., WithTaskStore(taskstore.NewInMemory(nil)))` and `a2asrv.NewJSONRPCHandler`. A2A v1.0 JSON RPC `SendStreamingMessage` produces SSE JSON RPC frames through a2a-go. A2A tasks are intentionally in memory; a lost stream is retried by the caller and investigation records stay in PostgreSQL.
- **Bearer middleware**: small standard HTTP middleware compares `Authorization: Bearer <token>` in constant time, rejects missing or wrong tokens with HTTP 401, and leaves the public super card unauthenticated.

Alternatives considered: exposing only the super agent and using a local ADK subagent. Rejected because the agreed design requires the super agent to communicate with other agents over A2A. Exposing both endpoints without auth was rejected by the security decision.

### 4. Model service and config

Use the existing Azure AI Foundry chat deployment through ADK `model/openaimodel` with `openaimodel.APIChatCompletions` (`POST /chat/completions`). The Foundry unified v1 endpoint is `https://<subdomain>.services.ai.azure.com/openai/v1`, with the deployment name as the model. `openaimodel` sends the API key as `Authorization: Bearer`, so a gated contract test must confirm the Foundry deployment accepts it before agents are enabled; if it does not, replace only the model constructor with a thin compatible adapter and keep the same configuration.

Config uses the existing koanf loader with `BOILERPLATE_LLM__BASE_URL`, `BOILERPLATE_LLM__API_KEY` and `BOILERPLATE_LLM__MODEL`. The LLM section is optional so the existing backend can boot without agent configuration; when any field is present all three are required. `browser-agent-infra` must update its app module variables from `LLM_*` to `BOILERPLATE_LLM__*` in a later task. No secrets or endpoints are hardcoded.

`model/openaimodel` is marked experimental in v2.11.0; it ignores `HTTPOptions.Headers` by design. The package is pinned and covered by a contract test. ADK tools are in-process function tools, so no MCP server or external tool framework is added.

Alternative considered: Gemini Developer API or Vertex AI. Rejected because the infrastructure repo already provisions Azure AI Foundry for this agent and a new provider would add unused infrastructure.

### 5. Investigation storage

Add one PostgreSQL table, `investigations`, with the fields from the spec. The evidence snapshot is a JSONB object with eight internal sections (`schema_version`, `captured_at`, `signals`, `risk_indicators`, `rule_hits`, `similarity_result`, `session_anomalies`, `decision`). These are internal record fields, not the TBD-6/TBD-11 public fingerprint wire schema. `session_id` is a UUID reference without a foreign key until a `sessions` table exists. No prompts or raw responses are stored.

Constraints: primary key on `id`, status check, a partial unique index on `(session_id)` where status is `pending` or `running`, indexes on `(session_id, created_at DESC)` and `status`, object check on `evidence_snapshot`, completed rows require result fields and `model_id`, failed rows require `failure_reason`, and terminal rows are immutable. Status only moves forward. Both the database and the service layer enforce these rules.

Alternative considered: normalized evidence tables or an outbox table. Rejected because the detection pipeline schema does not exist yet and the service plus task-ID sweep covers enqueue recovery without another table.

### 6. Trigger, queue and failure handling

The service creates a pending record from a session ID and snapshot, taking `requester` from the auth context. It enqueues an asynq task on the `low` queue with the investigation ID as the task ID, and returns the existing open investigation on a repeat request. A low queue sweep re-enqueues pending investigations left behind by an enqueue error or crash between insert and enqueue. Later task work splits asynq into the fast server (`critical`, `default`) and slow server (`low`).

The worker runs the investigation agent on the snapshot and validates structured output: summary, explanation, recommendation in the three allowed choices, and citations whose rule IDs exist in the snapshot's `rule_hits`. Invalid JSON, missing fields, unsupported recommendations or unknown-rule citations are never stored. They follow the same retry and backoff path as model errors; after the retry limit the row becomes `failed` with `failure_reason`. Redelivered terminal tasks do nothing. Numeric retry and backoff values stay configuration, not Phase I facts.

### 7. Admin API and analyst queries

Routes live under `/api/v1/admin/investigations`: create, list filtered by session and status, read by ID, and `POST /query`. They sit behind the existing authenticated middleware; the exact admin role rule remains TBD-10 and requester never comes from the request body.

`POST /api/v1/admin/investigations/query` accepts A2A v1.0 JSON RPC 2.0 requests with the same SSE JSON RPC framing as the Intelo agent service: `SendMessage` returns one JSON RPC response and `SendStreamingMessage` returns SSE frames whose data are JSON RPC responses carrying A2A events. a2a-go v2.9.0 implements A2A v1.0 and defines these method names; the Intelo reference's `message/send` and `message/stream` are earlier protocol spellings, so this design follows the v1.0 standard. The handler forwards to the super agent over A2A. A query has an optional session filter and may search one or many stored investigations. Missing evidence is answered by the agent, not converted to a 404.

## Risks / Trade-offs

- **ADK Go and `openaimodel` are fast-moving, and `openaimodel` is experimental** -> pin exact versions, keep model construction isolated, and gate enablement on the Foundry contract test.
- **Foundry key auth through `openaimodel` is unverified live** -> contract test with `BROWSER_SHIELD_LLM_CONTRACT=1`; fall back to a small compatible adapter if needed.
- **Single binary calls itself over A2A** -> inline specialist card plus configurable base URL avoids startup fetch loops; tests use an `httptest` server to exercise the real network hop.
- **Enqueue and insert are not atomic** -> task ID equals investigation ID and the pending sweep re-enqueues safely.
- **In-memory A2A tasks disappear on restart** -> acceptable because queries are read-only and investigation results are in PostgreSQL.
- **Admin role model is still open** -> routes require existing authenticated middleware and no anonymous path; TBD-10 remains open rather than inventing a role check.

## Migration Plan

The first pass adds dependencies, optional LLM config and the `internal/agents` starter package with tests; no production route is mounted yet. Later tasks add the migration, repository, service, queue worker, admin handlers, router wiring, infra env rename and full tests. Rollback of the starter pass is removing the package, config section and dependency; no data migration is involved in this pass.

## Open Questions

- Exact retry count, backoff schedule, model timeout and pending-sweep interval are configuration values to choose during implementation.
- TBD-10 (admin auth and role model) stays open; the routes reuse existing authenticated middleware until it closes.

## Sources and links

Knowledge base and Phase I report (existing findings):

- AI investigation agent: Report §4.2.8; `agent_knowledge_base/knowledge_base/docs/04-what-system-modules.md`.
- Detailed AI investigation design: Report §4.3.6; `Project Report Final.pdf`.
- Interfaces and data: Tables 3.2, 4.5, 4.7, 4.9; `05-what-interfaces-and-data.md`.
- Async flow and failures: Table 4.4, Table 4.10; `07-when-flow-timing-and-failures.md`.
- Requirements and invariants: FR7 (FR7.1–FR7.3), NFR1–NFR3, NFR5–NFR7; `03-what-requirements.md` and `browsershield-fingerprint-domain`.
- Backend target map: `09-development-backend.md`; open TBDs: `10-open-decisions-tbd.md`.

New decisions and external references (not in the Phase I report):

- Google ADK Go v2.11.0: https://github.com/google/adk-go/releases/tag/v2.11.0 and https://pkg.go.dev/google.golang.org/adk/v2
- A2A Go v2.9.0: https://github.com/a2aproject/a2a-go/releases/tag/v2.9.0
- A2A protocol v1.0: https://a2a-protocol.org/latest/specification/
- Existing Azure AI Foundry wiring: `browser-agent-infra/modules/app/main.tf`, `browser-agent-infra/modules/ai/outputs.tf`, `browser-agent-infra/README.md`.
- JSON RPC sync and stream pattern reference: `retail-agents-backend/agents/src/a2a_agent/server/routes/a2a.py` (local Intelo reference checked during design).
