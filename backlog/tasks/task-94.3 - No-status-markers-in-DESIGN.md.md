---
id: TASK-94.3
title: No status markers in DESIGN.md
status: To Do
assignee: []
created_date: '2026-11-24T07:59:29Z'
labels: []
dependencies: []
parent_task_id: TASK-94
type: docs
ordinal: 165000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
§1 to §15 mark each item as implemented, partial, planned or open, and a partial item says what is missing. A marker is sometimes the only record that something is not built or not decided.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 No item of `DESIGN.md` is marked implemented, partial, planned or open, and no sentence says what is or is not built
- [ ] #2 Whatever a marker was the only record of, that it is not built or not decided, is a task, a spike or a draft
- [ ] #3 The introduction of `DESIGN.md` says what the document is: the design, with the backlog for progress
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
