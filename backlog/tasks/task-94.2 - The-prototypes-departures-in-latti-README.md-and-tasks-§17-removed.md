---
id: TASK-94.2
title: The prototype's departures in latti/README.md and tasks, §17 removed
status: To Do
assignee: []
created_date: '2026-11-24T07:59:29Z'
labels: []
dependencies: []
parent_task_id: TASK-94
type: docs
ordinal: 164000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
§17 says what the `latti` package does differently from the design: 20 items over 479 lines. What the prototype is belongs in `latti/README.md`, which already lists how it differs from cabal-install; what is to be removed of it is work, and belongs in tasks.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 What §17 says the prototype is and does is in `latti/README.md`
- [ ] #2 Every departure of §17 that is to be removed has a task
- [ ] #3 `DESIGN.md` has no §17, and no file cites it
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
