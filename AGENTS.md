# Agents — browser-agent-backend

Go backend for BrowserShield (single binary, http + worker roles). Read
`ARCHITECTURE.md` for the layered design (Echo → middleware → Handler →
Service → Repository → PostgreSQL/pgx, Redis, asynq) before changing code.

## Clone-time setup (skills + specs)

Agent assets are **linked sibling repos**, not git submodules. Keep these two
repos next to `browser-agent-backend/` in the workspace:

- `../browser-agent-skills` ([`BrowserShield/browser-agent-skills`](https://github.com/BrowserShield/browser-agent-skills)) — closed, locked skill collection (51 skills; this repo links the backend 15).
- `../browser-agent-specs` ([`BrowserShield/browser-agent-specs`](https://github.com/BrowserShield/browser-agent-specs)) — OpenSpec store (`openspec/{specs,changes}`) plus `docs/{backend,frontend,shared}/`.

```bash
# from the workspace folder that contains browser-agent-backend
git clone https://github.com/BrowserShield/browser-agent-skills.git
git clone https://github.com/BrowserShield/browser-agent-specs.git
cd browser-agent-backend
openspec status   # specs resolve via ./openspec symlink into ../browser-agent-specs/openspec
```

Link map:

- `.agents/skills/<name>` (backend 15) → symlinks into
  `../../../browser-agent-skills/skills/<name>`. The 7 `openspec-*` folders
  next to them are CLI-generated real folders (`openspec update` refreshes).
- `./openspec` → symlink to `../browser-agent-specs/openspec` (the store's
  config, specs and changes). Editing specs from this repo writes into the
  sibling `browser-agent-specs` repo — commit the change there.

Global alternative (for machines/repos that read `~/.agents/skills`): from
a clone of `browser-agent-skills`, run
`scripts/install.sh backend --global` to copy the same locked backend
profile into `~/.agents/skills/`.

## Rules of the road

- **Specs before code** for new behaviour: backend capabilities are
  `specs/backend/` in the store; narrative in the store's
  `docs/backend/` + `docs/shared/`. Phase I values marked TBD (auth
  scheme, wire fields, header names, risk weights, numeric targets) must
  be decided by an OpenSpec change — never invented in code.
- **Locked skills are not edited in place.** `.agents/skills/<name>` are
  symlinks into the sibling `browser-agent-skills` repo. To change a skill,
  edit it in that repo, commit and push there. Editing through the symlink
  edits the sibling repo working tree. The custom `browsershield-go-backend`
  and `browsershield-fingerprint-domain` skills state the backend conventions
  and Phase I domain invariants — follow them.
- **Specs are edited in the specs repo.** `./openspec` symlinks into
  `../browser-agent-specs`; edit and commit spec changes in that repo,
  same as skills.
- OpenSpec workflow skills (`openspec-*` in `.agents/skills/`) are
  CLI-generated; refresh with `openspec update`, don't hand-edit.
- Verify before finishing: `task test` passes; `openspec validate --all`
  passes for spec changes.
