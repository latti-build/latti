---
id: TASK-27
title: 'M2 done: cabal-parsing-description builds under latti against a snapshot'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:15:26Z'
labels: []
dependencies:
  - TASK-24
  - TASK-25
  - TASK-26
type: chore
ordinal: 76000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
M2, dependencies from a snapshot, proves package sources, the store for dependencies, the environment, and `latti run` as `uv run`, without a solver.

Scope. `packages:` with paths and `hackage:NAME`; the Hackage index as a source (TASK-24); a snapshot as the resolution (TASK-25); tarball fetch and hash; store packages built with the same engine; `latti run ghci` seeing the environment, with `dependencies:` and `--with` packages exposed and their executables on the PATH; the lease that keeps an environment from collection while a command runs; the Windows library path (TASK-26). Setup mode is not yet needed if the chosen test project avoids Custom dependencies.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `cabal-parsing-description` builds under `latti` against a snapshot
- [ ] #2 It holds on Windows too, in CI
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Comments

<!-- COMMENTS:BEGIN -->
created: 2026-11-30T09:15:26Z

---

Archived as a container. The snapshot it names waits for TASK-25; `cabal-parsing-description` builds under `latti` from `latti.lock` (the bootstrap export); the environment work is TASK-26, TASK-121 and TASK-122; Windows is TASK-66 and TASK-67.

---
<!-- COMMENTS:END -->
