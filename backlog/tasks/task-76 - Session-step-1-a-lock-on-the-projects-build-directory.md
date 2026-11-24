---
id: TASK-76
title: 'Session step 1: a lock on the project''s build directory'
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:51Z'
labels:
  - session
  - cli
dependencies: []
type: feature
ordinal: 144000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Two latti processes on one project are not serialised: nothing locks `.latti/`. An editor runs the helper (TASK-81) while the user runs `latti build`; without a lock both build the same unit into the same directory.

`latti` takes an exclusive lock on a file in `.latti/` for as long as it plans or builds, and says so when it waits, as cargo does on its build directory. `GHC.IO.Handle.Lock` (`hLock`) in `base` works on Windows too. Every command but `update` takes it: even a dry run writes `plan.json`, and `latti plan` unpacks sources, so no command only reads; the traces and kept values of planning tasks are written by every command too.

A decision of its own: recorded in `DESIGN.md` §9 before the code, with the store's locking in mind (the store will need one lock per output, not per project).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §9 records the decision, before the code
- [ ] #2 `latti` holds an exclusive lock on a file in `.latti/` for as long as it plans or builds; every command but `update` takes it
- [ ] #3 A second `latti` on the same project waits, and says "Waiting for another latti on this project"
- [ ] #4 `latti run` holds the lock while it builds, not while the program runs
- [ ] #5 It works on Windows
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
