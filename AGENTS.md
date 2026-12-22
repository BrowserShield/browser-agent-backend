# Agents — browser-agent-backend

Go backend for BrowserShield (single binary, http + worker roles). Read
`ARCHITECTURE.md` for the layered design (Echo → middleware → Handler →
Service → Repository → PostgreSQL/pgx, Redis, asynq) before changing code.

## Clone-time setup (skills + specs)

- **OpenSpec store:** `openspec/` is tracked directly in this repository. No
  submodule or external clone is needed for specs.
- **Locked skills:** `.agents/skills/<name>` symlinks point at the sibling
  `browser-agent-skills` repo ([`BrowserShield/browser-agent-skills`](https://github.com/BrowserShield/browser-agent-skills),
  51 skills; this repo links the backend 15). Keep that repo next to
  `browser-agent-backend/` in the workspace.

```bash
# from the workspace folder that contains browser-agent-backend
git clone https://github.com/BrowserShield/browser-agent-skills.git
cd browser-agent-backend
openspec status   # reads the tracked openspec/ directory
```

Link map:

- `.agents/skills/<name>` (backend 15) → symlinks into
  `../../../browser-agent-skills/skills/<name>`. The 7 `openspec-*` folders
  next to them are CLI-generated real folders (`openspec update` refreshes).
- `./openspec` → tracked store directory (`config.yaml`, `specs/`, `changes/`).
  Edit and commit spec changes directly in this repo.

Global alternative (for machines/repos that read `~/.agents/skills`): from
a clone of `browser-agent-skills`, run
`scripts/install.sh backend --global` to copy the same locked backend
profile into `~/.agents/skills/`.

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
- **Locked skills are not edited in place.** `.agents/skills/<name>` are
  symlinks into the sibling `browser-agent-skills` repo. To change a skill,
  edit it in that repo, commit and push there. Editing through the symlink
  edits the sibling repo working tree. The custom `browsershield-go-backend`
  and `browsershield-fingerprint-domain` skills state the backend conventions
  and Phase I domain invariants — follow them.
- **Specs are edited directly in `openspec/`** and committed with the backend
  code. No submodule pin exists for specs.
- OpenSpec workflow skills (`openspec-*` in `.agents/skills/`) are
  CLI-generated; refresh with `openspec update`, don't hand-edit.
- Verify before finishing: `task test` passes; `openspec validate --all`
  passes for spec changes.
