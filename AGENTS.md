# Agents — browser-agent-backend

Go backend for BrowserShield (single binary, http + worker roles). Read
`ARCHITECTURE.md` for the layered design (Echo → middleware → Handler →
Service → Repository → PostgreSQL/pgx, Redis, asynq) before changing code.

## Clone-time setup (skills + specs)

This repo's agent skills are a **closed, locked copy** from
[`BrowserShield/browser-agent-skills`](https://github.com/BrowserShield/browser-agent-skills)
(pinned in `skills-lock.json`). After cloning:

```bash
npx skills install   # restore the 15 locked skills into ./.agents/skills/
```

Global alternative (for machines/repos that read `~/.agents/skills`): from
a clone of `browser-agent-skills`, run
`scripts/install.sh backend --global` to copy the same locked backend
profile into `~/.agents/skills/`.

Specifications live in the
[`browser-agent-specs`](https://github.com/BrowserShield/browser-agent-specs)
OpenSpec store — this repo is store-only (`openspec/config.yaml` →
`store: browser-agent-specs`, no local `openspec/specs/`):

```bash
git clone https://github.com/BrowserShield/browser-agent-specs.git ../browser-agent-specs
openspec store register ../browser-agent-specs   # once per machine
openspec status                                    # must print "Using OpenSpec root: browser-agent-specs"
```

## Rules of the road

- **Specs before code** for new behaviour: backend capabilities are
  `specs/backend/` in the store; narrative in the store's
  `docs/backend/` + `docs/shared/`. Phase I values marked TBD (auth
  scheme, wire fields, header names, risk weights, numeric targets) must
  be decided by an OpenSpec change — never invented in code.
- **Locked skills are not edited in place.** `.agents/skills/` folders are
  copies pinned to a `browser-agent-skills` commit. To change a skill, edit
  it in that repo, then refresh here with
  `npx skills add BrowserShield/browser-agent-skills -s <names> -p --copy`.
  The custom `browsershield-go-backend` and
  `browsershield-fingerprint-domain` skills in `.agents/skills/` state the
  backend conventions and Phase I domain invariants — follow them.
- OpenSpec workflow skills (`openspec-*` in `.agents/skills/`) are
  CLI-generated; refresh with `openspec update`, don't hand-edit.
- Verify before finishing: `task test` passes; `openspec validate --all`
  passes for spec changes.
