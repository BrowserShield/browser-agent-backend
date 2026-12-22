---
name: browsershield-go-backend
description: BrowserShield Go backend conventions. Use when working in browser-agent-backend or writing Go code for the BrowserShield service (Echo handlers, services, repositories, pgx/PostgreSQL, Redis, asynq workers, tern migrations, Taskfile workflows). Enforces the existing layered architecture instead of inventing new patterns.
---

# BrowserShield Go Backend

Custom skill for `BrowserShield/browser-agent-backend`. The Phase I design
(`documentation` repo, *Project Report Final*) describes a single Go binary
with http + worker roles over PostgreSQL and Redis/asynq; the backend repo is
a Go clean-layered template. Follow the code that exists — do not introduce
new frameworks, ORMs, queues, or layout patterns without an OpenSpec change
in the `browser-agent-specs` store.

## Architecture (from `browser-agent-backend/ARCHITECTURE.md`)

Layered, dependencies flow downward, no circular dependencies:

```
Echo router → middleware → Handler → Service → Repository → infrastructure
```

- Middleware stack already exists: rate limiting, Clerk auth, request ID,
  tracing, context enhancement, logging (request ID/trace in every response).
- Layers under `internal/`: `handler`, `service`, `repository`, `model`
  (domain models + DTOs), `middleware`, `router`, `config`, `database`,
  `cache` (Redis), `lib`, `errs`, `validation`, `logger`, `otel`, `server`.
- Services/repositories are HTTP-agnostic. User ID, request ID and trace IDs
  travel via `context.Context`; background jobs inherit request context.
- Manual dependency injection via constructors wired in `main.go`. No DI
  framework. Keep the dependency graph explicit there.

## Rules

1. **Handlers** validate input (request validation layer), call the service,
   and shape the response. No business logic, SQL, or cache access in handlers.
2. **Services** hold business logic, orchestrate repositories/cache/jobs,
   and stay free of HTTP types (no `echo.Context`).
3. **Repositories** own data access behind a Querier interface supporting
   pool and transaction contexts. Parameterized queries only — never string
   built SQL.
4. **Errors** follow RFC 7807 Problem Details, constructed via the `errs`
   types. Consistent structure on every endpoint; request ID on every error.
5. **Migrations** are tern files in `internal/database/migrations/`. Use the
   Taskfile (`task migrations:new|up`) instead of hand-creating folders or
   applying SQL ad hoc. Never edit an applied migration; add a new one.
6. **Background work** goes through the asynq queue (Redis). Tasks must be
   idempotent (see `browsershield-fingerprint-domain` for package-ID rule)
   and safe to retry/re-run from the archive.
7. **Cache** (Redis/go-redis) is disposable by design: anything cached must
   be rebuildable from PostgreSQL, which is the system of record.
8. **Config** via the existing config layer (koanf + env, see `.env.example`).
   Never hardcode secrets, DSNs, or endpoints.

## Workflow

Use the Taskfile in the repo root; discover exact targets instead of
guessing:

```bash
task --list          # see available tasks
task run             # run the service
task compose:up      # start Postgres/Redis dependencies
task test            # tests (testcontainers spin real Postgres/Redis)
task migrations:up   # apply migrations
task tidy            # go mod tidy
```

- Test with the existing suite first: `task test` must pass before and after
  changes. Integration tests use testcontainers — do not replace them with
  mocks of Postgres/Redis where the existing tests use real containers.
- Lint with the repo's `.golangci.yml` config when available.
- Single Go binary: http and worker roles ship in one binary
  (`cmd/`). Preserve that; add roles as modes of the same binary, not new
  services, unless a spec says otherwise.

## OpenSpec first

New endpoints, tables, queues, or behaviour changes are planned in the
`browser-agent-specs` store (this repo connects to it via
`openspec/config.yaml` → `store: browser-agent-specs`). Do not invent
request/response fields, auth schemes, or thresholds in code that the spec
leaves TBD — check the store first, and propose a change there instead.
