---
id: TASK-94.4
title: 'The rules: CLAUDE.md, the Definition of Done, the tasks'' wording'
status: Done
assignee:
  - '@claude'
created_date: '2026-11-24T07:59:30Z'
updated_date: '2026-11-24T08:33:30Z'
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
- [x] #1 `CLAUDE.md` has no rule about statuses, §16 or §17, and says that `DESIGN.md` changes only when the design does
- [x] #2 The Definition of Done default in `backlog/config.yml`, and the item each open task carries, say the same
- [x] #3 No task's description or criterion speaks of an item's status in `DESIGN.md`, or of §16 or §17
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
`CLAUDE.md` has no rule about statuses, §16 or §17: it says that `DESIGN.md` states the design, says nothing about progress and changes only when the design does, that an open question is a spike, and that what `latti` does differently is in `latti/README.md`. The fourth Definition of Done default says the same, and so does the item on each of the 73 open tasks that carried the old one. No task but this one and its siblings speaks of an item's status, of §16 or of §17. Verified: `cabal build all`; `cabal test all` (14 suites pass); `sh bootstrap/check.sh` (the export is the fixpoint, unchanged); `cabal run latti-projects` (8 projects ok); `backlog doctor` and the model check clean.
<!-- SECTION:FINAL_SUMMARY:END -->
