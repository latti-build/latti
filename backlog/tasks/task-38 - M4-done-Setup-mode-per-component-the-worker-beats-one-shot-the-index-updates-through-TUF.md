---
id: TASK-38
title: >-
  M4 done: Setup mode per component, the worker beats one-shot, the index
  updates through TUF
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T08:48:00Z'
labels: []
milestone: m-4
dependencies:
  - TASK-34
  - TASK-35
  - TASK-36
  - TASK-37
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
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
