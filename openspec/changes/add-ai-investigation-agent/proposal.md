# Proposal

## Why

The Phase I design requires an external LLM investigation agent that explains flagged sessions, summarises anomalies, recommends mitigations and answers analyst natural-language queries without ever changing a decision (Report §4.2.8, FR7, FR7.3). The backend still has no agent package, A2A interface or model client. This change defines the full investigation vertical slice and starts it with the agent package only, so later work plugs into stable boundaries.

## What Changes

- Add the `backend/ai-investigation` capability with requirements for agent isolation, A2A exposure and delegation, the investigation record and snapshot, one open investigation per session, low queue dispatch, output validation, retries, analyst queries and failure behaviour.
- Add `internal/agents` using Google ADK Go v2.11.0 and A2A Go v2.9.0, with a super agent at `/a2a/super` and an investigation specialist at `/a2a/investigation`. The super agent streams A2A events over SSE and calls the specialist over A2A.
- Store investigations in one PostgreSQL `investigations` table with a JSONB evidence snapshot, immutable terminal rows and a partial unique index for one open investigation per session.
- Add a service method and admin endpoints under `/api/v1/admin/investigations` to request, list, read and query investigations. The query route accepts A2A v1.0 JSON RPC 2.0 methods `SendMessage` and `SendStreamingMessage`.
- Use the Azure AI Foundry chat deployment already provisioned in `browser-agent-infra` through ADK `model/openaimodel` with `BOILERPLATE_LLM__BASE_URL`, `BOILERPLATE_LLM__API_KEY` and `BOILERPLATE_LLM__MODEL`.
- The first implementation pass ships the dependencies, LLM config fields and `internal/agents` starters with tests. Database, queue, worker, admin handlers, router wiring and infra updates stay as tasks in this same change.

## Capabilities

### New Capabilities

- `backend/ai-investigation`: bounded AI investigation agents, A2A super and specialist agents, investigation records and evidence snapshots, low queue execution, output validation, analyst queries and failure behaviour.

### Modified Capabilities

None.

## Out of Scope

- Detection pipeline tables, fingerprint compute and rule evaluation; `session_id` stays a reference without a foreign key until a sessions table exists.
- Any path for AI output to create, change, expire or delete a decision, rule or enforcement action.
- Dashboard UI changes and the dashboard authentication or role model (TBD-10 remains open).
- Specialists other than the investigation agent, and peer agent calls beyond the super agent calling the investigation agent.
- Closing Phase I TBD-6, TBD-7, TBD-10, TBD-11 or TBD-12, or fixing numeric latency and throughput targets.
- Persisting A2A tasks across restarts; task state stays in memory.

## Impact

- `browser-agent-specs`: new capability `backend/ai-investigation`, change proposal, design and tasks, plus narrative updates when the capability lands.
- `browser-agent-backend`: `go.mod` and `go.sum`, `internal/config`, new `internal/agents` package and tests. Later tasks touch `internal/database/migrations`, `internal/model`, `internal/repository`, `internal/service`, `internal/lib/job`, `internal/handler`, `internal/router` and `cmd/browser-agent-backend`.
- `browser-agent-infra`: environment variable names for the existing Foundry chat deployment, updated from `LLM_*` to `BOILERPLATE_LLM__*`.
- Dependencies: `google.golang.org/adk/v2 v2.11.0` and `github.com/a2aproject/a2a-go/v2 v2.9.0`; Go directive moves from 1.26.5 to 1.26.12.
