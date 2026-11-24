---
id: TASK-57
title: Resolution as a planning task
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:41Z'
labels:
  - planning
  - solver
dependencies:
  - TASK-56
priority: high
type: enhancement
ordinal: 125000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Resolution is a stage of planning (`DESIGN.md` §8), between the workspace and the configured target graph. As a task, its value is what the lock records: read from the lock when it fits (`Latti.LockedPlan`) and solved otherwise (`Latti.Solve`), with the index entries it reads as inputs, in place of the inherited `IndexUtils`. The lock is written from the value by the command, not by the task.

A stage is not wrapped in a task while its code still reads the file system by itself: it lands as the inherited code of the stage is replaced by Lattice's own, written as tasks.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Resolution is a task whose value is what the lock records: read from the lock when it fits, solved otherwise
- [ ] #2 The index entries it reads are inputs, in place of the inherited `IndexUtils`
- [ ] #3 The lock is written from the value by the command, not by the task
- [ ] #4 The oracle (TASK-55) covers its inputs
- [ ] #5 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [ ] #6 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
