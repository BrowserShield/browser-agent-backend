# Agents — browser-agent-backend

Go backend for BrowserShield (single binary, http + worker roles). Read
`ARCHITECTURE.md` for the layered design (Echo → middleware → Handler →
Service → Repository → PostgreSQL/pgx, Redis, asynq) before changing code.

## Clone-time setup (skills + specs)

Agent assets are **linked repos** — git submodules under `submodules/`:

- `submodules/browser-agent-skills` ([`BrowserShield/browser-agent-skills`](https://github.com/BrowserShield/browser-agent-skills)) — closed, locked skill collection (51 skills; this repo links the backend 15).
- `submodules/browser-agent-specs` ([`BrowserShield/browser-agent-specs`](https://github.com/BrowserShield/browser-agent-specs)) — OpenSpec store (`openspec/{specs,changes}`) plus `docs/{backend,frontend,shared}/`.

```bash
git clone --recurse-submodules https://github.com/BrowserShield/browser-agent-backend.git
# existing clone instead:
git submodule update --init --recursive
openspec status   # specs resolve via ./openspec symlink into the specs submodule
```

Link map:

- `.agents/skills/<name>` (backend 15) → symlinks into
  `submodules/browser-agent-skills/skills/<name>`. The 7 `openspec-*` folders
  next to them are CLI-generated real folders (`openspec update` refreshes).
- `./openspec` → symlink to `submodules/browser-agent-specs/openspec` (the
  store's config, specs and changes). Editing specs from this repo writes
  into the submodule working tree — commit there, then bump the pin here.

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
  symlinks into the `submodules/browser-agent-skills` submodule (pinned
  commit). To change a skill, edit it in that repo, commit+push there, then
  bump the pin here (`git submodule update --remote
  submodules/browser-agent-skills`, commit). Editing through the symlink
  changes the submodule working tree, not this repo. The custom
  `browsershield-go-backend` and `browsershield-fingerprint-domain` skills
  state the backend conventions and Phase I domain invariants — follow them.
- **Specs are edited in the specs submodule.** `./openspec` symlinks into
  `submodules/browser-agent-specs`; commit spec changes there and bump the pin
  here, same as skills.
- OpenSpec workflow skills (`openspec-*` in `.agents/skills/`) are
  CLI-generated; refresh with `openspec update`, don't hand-edit.
- Verify before finishing: `task test` passes; `openspec validate --all`
  passes for spec changes.
