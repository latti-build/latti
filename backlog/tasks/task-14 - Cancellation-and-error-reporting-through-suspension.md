---
id: TASK-14
title: Cancellation and error reporting through suspension
status: Scoping
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:02:00Z'
labels:
  - engine
milestone: m-0
dependencies: []
ordinal: 103000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-engine` has error propagation and no cancellation. M0 must answer how cancellation and error reporting flow through suspension, where a task waits on another's result.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 An interrupt cancels the running actions and their processes, on Linux and on Windows
- [ ] #2 The traces a cancelled build leaves are ones the next build uses
- [ ] #3 `DESIGN.md` §11 says how cancellation and errors flow through suspension
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
