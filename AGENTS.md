# Agents — browser-agent-backend

Go backend for BrowserShield (single binary, http + worker roles). Read
`ARCHITECTURE.md` for the layered design (Echo → middleware → Handler →
Service → Repository → PostgreSQL/pgx, Redis, asynq) before changing code.

## Clone-time setup (skills + specs)

Everything is tracked directly in this repository. No git submodules and no
sibling clones are needed to run the backend or OpenSpec.

- **OpenSpec store:** `openspec/` is tracked here (`config.yaml`, `specs/`,
  `changes/`).
- **Locked skills:** `.agents/skills/<name>` are tracked copies of the 15
  backend skills from
  [`BrowserShield/browser-agent-skills`](https://github.com/BrowserShield/browser-agent-skills)
  (51 skills in the upstream repo), plus a local copy of the `git-commit`
  skill from `~/.claude/skills/git-commit`.

```bash
openspec status   # reads the tracked openspec/ directory
```

Layout:

- `.agents/skills/<name>` (backend 15) → real directories copied from
  `BrowserShield/browser-agent-skills`, plus `git-commit` copied from the
  global skill. The 7 `openspec-*` folders next to them are CLI-generated
  (`openspec update` refreshes).
- `./openspec` → tracked store directory (`config.yaml`, `specs/`, `changes/`).
  Edit and commit spec changes directly in this repo.

## Rules of the road

- **Write the OpenSpec first, directly in this repo (not a submodule).**
  Create or update the spec under `openspec/` before writing code. Backend
  capabilities live in `openspec/specs/backend/`; narrative for the store is
  `docs/backend/` + `docs/shared/`. Phase I values marked TBD (auth scheme,
  wire fields, header names, risk weights, numeric targets) must be decided
  by an OpenSpec change — never invented in code.
- **Copy specs over from `browser-agent-specs` when needed.** If a spec or
  change was authored in the sibling `browser-agent-specs` repo, copy the
  files into `openspec/` (whole store:
  `cp -a ../browser-agent-specs/openspec/. openspec/`) and commit them here
  before implementation. Do not add a git submodule, wrapper directory, or
  symlink back to `browser-agent-specs`.
- **Locked skills are copied in, not linked.** `.agents/skills/<name>` are
  tracked copies from `browser-agent-skills`. Do not edit locked skill copies
  in place: make the change in the upstream `browser-agent-skills` repo,
  commit and push there, then copy the updated skill folder into
  `.agents/skills/<name>` and commit it here. The custom
  `browsershield-go-backend` and `browsershield-fingerprint-domain` skills
  state the backend conventions and Phase I domain invariants — follow them.
- **Specs are edited directly in `openspec/`** and committed with the backend
  code. No submodule pin exists for specs.
- OpenSpec workflow skills (`openspec-*` in `.agents/skills/`) are
  CLI-generated; refresh with `openspec update`, don't hand-edit.
- Verify before finishing: `task test` passes; `openspec validate --all`
  passes for spec changes. Install the tracked pre-commit hook once per clone
  with `task hooks:install`; it formats staged Go files and runs
  `golangci-lint run ./...` using `.golangci.yml`.

## Feature workflow

For new features or behaviour changes, run the skills in this order:

1. **Context and research:** Use the `deep-research` skill for current library,
   API and domain context, and the `architect` skill to ground the design in
   this codebase, existing specs and open decisions.
2. **Write the OpenSpec proposal:** Write the OpenSpec proposal, specs, design
   and tasks directly in `openspec/`, then validate with
   `openspec validate --all`. Wait for explicit approval before writing code.
3. **Develop:** After approval, use the `develop` skill with the approved
   OpenSpec change to implement the work.
4. **Test and verify:** Use the `test` skill to add or update tests, then
   verify the output with `task test`, `openspec validate --all`, formatting
   and lint checks. Check the result against the acceptance criteria before
   creating a PR.
5. **Create the PR and wait:** Create the pull request after verification and
   wait for review and approval before merging.
