---
id: TASK-6.3
title: The graph in the engine's Path from the analysis on
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - engine
dependencies: []
parent_task_id: TASK-6
type: enhancement
ordinal: 34000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The analysis makes a graph of `FilePath`s, which is converted for the engine every run; making the engine's graph is a twelfth of the allocation of a no-op `latti build`. Rooted paths in the rest of `Latti.*` (TASK-1.4) removes the same conversion from the analysis's side; either can come first.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The graph is in the engine's `Path` from the analysis on, with no conversion for the engine on each run
- [ ] #2 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
