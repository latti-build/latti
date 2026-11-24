---
id: TASK-94.4
title: 'The rules: CLAUDE.md, the Definition of Done, the tasks'' wording'
status: To Do
assignee: []
created_date: '2026-11-24T07:59:30Z'
labels: []
dependencies: []
parent_task_id: TASK-94
type: docs
ordinal: 166000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`CLAUDE.md` tells how to move an item between open, planned and implemented and how to keep §16 and §17; the fourth Definition of Done item, which every task carries, asks for the item's status and §17; and tasks' criteria say "as planned" and "§16 item N is closed".
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `CLAUDE.md` has no rule about statuses, §16 or §17, and says that `DESIGN.md` changes only when the design does
- [ ] #2 The Definition of Done default in `backlog/config.yml`, and the item each open task carries, say the same
- [ ] #3 No task's description or criterion speaks of an item's status in `DESIGN.md`, or of §16 or §17
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
