---
id: TASK-38
title: >-
  M4 done: Setup mode per component, the worker beats one-shot, the index
  updates through TUF
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:15:27Z'
labels: []
dependencies:
  - TASK-35
  - TASK-36
  - TASK-37
type: chore
ordinal: 87000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
M4 proves the remaining infrastructure.

Scope. The worker pool with a measured gain on a Template Haskell heavy package (TASK-35); per-component Setup mode on a `cabal-doctest` package (TASK-36); the Hackage index through `haskell-tuf` against the real repository (TASK-37).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A Custom package builds through per-component Setup mode
- [ ] #2 The worker beats one-shot on the chosen package
- [ ] #3 The index updates through TUF
- [ ] #4 It holds on Windows too, in CI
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
created: 2026-11-30T09:15:27Z

---

Archived as a container. Each criterion is its own task: a unit per component of a Custom package is TASK-36, the worker is TASK-35, the index over haskell-tuf is TASK-37.

---
<!-- COMMENTS:END -->
