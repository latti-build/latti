---
id: TASK-2.8
title: The build graph kept in the engine's form
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - engine
dependencies:
  - TASK-2.7
  - TASK-1.5
parent_task_id: TASK-2
priority: high
type: enhancement
ordinal: 11000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The last stage's value is the graph as the engine holds it, in `Path` form with its command digests, so that a no-op run checks planning's inputs, reads that one value and runs the engine's check, and plans nothing.

A graph stored with `String` paths is not it: decoding one costs a fifth to a third of planning it. Rooted paths in the engine's keys (TASK-1.5), a fifteenth, decide the form with the store's relocatability (TASK-9).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The last stage's value is the graph as the engine holds it, in `Path` form with its command digests
- [ ] #2 A no-op run checks planning's inputs, reads that one value, runs the engine's check, and plans nothing
- [ ] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [ ] #4 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
