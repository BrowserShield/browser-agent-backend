# Tasks

## 1. Starter package and dependencies

- [x] 1.1 Add `google.golang.org/adk/v2 v2.11.0` and `github.com/a2aproject/a2a-go/v2 v2.9.0`, raise the Go directive to 1.26.12, and verify `GOFLAGS=-mod=readonly go test ./internal/agents/...` resolves cleanly.
- [x] 1.2 Add optional `LLM *LLMConfig` config fields for `BOILERPLATE_LLM__BASE_URL`, `BOILERPLATE_LLM__API_KEY` and `BOILERPLATE_LLM__MODEL`, validate that all three are present and use http/https when configured, and verify with config unit tests and `.env.example` documentation.
- [x] 1.3 Add `internal/agents` with `super`, `investigation` and `a2a` starters: instructions, read-only evidence tools and reader port, A2A cards, ADK executors, JSON RPC and SSE handlers, in-memory task stores, bearer auth middleware and route mounts. Verify package tests cover cards, auth rejection, evidence tools, super to investigation A2A delegation and SSE streaming.
- [x] 1.4 Add a contract test for the Azure AI Foundry deployment gated by env settings, and verify `go test ./internal/agents/...` passes without network access and runs the contract test only when explicitly enabled.

## 2. Persistence

- [ ] 2.1 Add a tern migration for `investigations` with the accepted fields, JSONB object check, status check, partial unique index on open investigations per session, completed/failed field checks, indexes and immutable terminal row trigger; verify `task migrations:up` and rollback on a test database.
- [ ] 2.2 Add investigation model and DTO types plus the evidence snapshot validation for all eight sections and device-level-only fields; verify unit tests reject invalid snapshots.
- [ ] 2.3 Add the pgx repository implementing the `internal/agents/investigation` reader port and investigation writes through `database.Querier` for pool and transaction contexts; verify repository integration tests cover create, conflict, list filters, reads and terminal immutability.

## 3. Service, queue and worker

- [ ] 3.1 Add the investigation service: create pending record with requester from context, return existing open record on repeat, enqueue with investigation ID as asynq task ID, list/get, and expose the pending sweep; verify service tests with real Postgres/Redis containers.
- [ ] 3.2 Split asynq into the fast server (`critical`, `default`) and slow server (`low`), register the investigation worker and pending sweep on the low queue, and configure retry/backoff; verify worker registration and retry tests.
- [ ] 3.3 Run the investigation agent from the low queue worker, validate structured output and snapshot-backed citations, retry invalid output, mark final failure with reason, and skip terminal redeliveries; verify with a fake model and real repository tests.

## 4. Admin API and routing

- [ ] 4.1 Add admin handlers for `POST /api/v1/admin/investigations`, `GET /api/v1/admin/investigations`, `GET /api/v1/admin/investigations/{id}` with RFC 7807 errors and requester from auth context; verify handler tests including validation and conflict-return behaviour.
- [ ] 4.2 Add `POST /api/v1/admin/investigations/query` accepting A2A v1.0 JSON RPC 2.0 `SendMessage` and `SendStreamingMessage`, forwarding to the super agent over A2A with SSE frame passthrough, optional session filter and agent-answered missing evidence; verify sync JSON, SSE, and missing-evidence tests plus streaming middleware exclusions.
- [ ] 4.3 Mount A2A mounts and admin routes in the Echo router behind existing auth middleware while keeping TBD-10 open; verify router tests cover 401 without auth and successful authenticated dispatch.

## 5. Infrastructure and knowledge base

- [ ] 5.1 Update `browser-agent-infra` app module environment variables and README from `LLM_*` to `BOILERPLATE_LLM__*` for the existing Foundry deployment; verify Terraform formatting and validation without applying.
- [x] 5.2 Record the new decisions in the BrowserShield knowledge base (docs, nodes, index, TBD register), rebuild `graph.json`/`graph.md`/`metadata.json` and reinstall the `browser-kg` skill; verify `python3 scripts/build_graph.py` and KB query checks.

## 6. Integration verification

- [ ] 6.1 Wire the starter runtime into `cmd/browser-agent-backend` configuration loading (without enabling public routes until admin auth decisions are settled) and verify the full binary boots without LLM variables set and fails clearly when agent config is partial.
- [ ] 6.2 Run `task test`, `gofmt`/`golangci-lint`, and `openspec validate --all --store browser-agent-specs`; verify all pass and record any environment-only skips.

## Workflow follow-up

- Archive the OpenSpec change with `openspec archive add-ai-investigation-agent` after implementation tasks are complete and verified.
- After implementation tasks are complete and verified, archive the OpenSpec change.
- Run the gated Foundry contract test against the deployed endpoint before enabling the agent routes in a shared environment.
