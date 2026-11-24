---
id: TASK-94.1
title: Open questions as spikes, §16 removed
status: In Progress
assignee:
  - '@claude'
created_date: '2026-11-24T07:59:28Z'
updated_date: '2026-11-24T08:03:45Z'
labels: []
dependencies: []
parent_task_id: TASK-94
type: docs
ordinal: 163000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
§16 holds 19 open questions, each with its options, whether it is a one-way or a two-way door, what settles it and when. Five are spikes already and repeat the text; the others are cited from tasks that cannot hold them.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Each question of §16 is in a spike, or in the task it settles with, with its options, its door and what settles it
- [ ] #2 `DESIGN.md` has no §16, and each place that pointed at an item names the task
- [ ] #3 No file cites §16
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
The 19 questions and where each went: 1 TASK-95; 2 TASK-28; 3 TASK-41 (`latti-hooks`) and TASK-35 (the worker plugin); 4 TASK-96; 5 TASK-9; 6 TASK-97; 7 TASK-98; 8 TASK-36; 9 TASK-17; 10 TASK-16; 11 TASK-99; 12 TASK-100 (globs), TASK-25 (the snapshot field), TASK-33, TASK-42 and TASK-43 (their commands) and DRAFT-2 (the commands with no design); 13 the `windows-export` tasks; 14 TASK-101; 15 TASK-102; 16 TASK-44; 17 TASK-103; 18 TASK-104; 19 TASK-105.

The alternatives item 17 rejected are design, and moved to §10. TASK-44 is retitled: that Lattice honours preferred versions is decided, how is not.
<!-- SECTION:NOTES:END -->
