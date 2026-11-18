---
id: TASK-58
title: The configured target graph as a planning task
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-18T09:41:00Z'
labels:
  - planning
  - project
dependencies:
  - TASK-53
  - TASK-57
priority: high
type: enhancement
ordinal: 126000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The configured target graph as a task, over Lattice's own configured unit (TASK-53), in place of `ProjectPlanning`'s, which costs a tenth of the allocation of a no-op `latti build` for resolving and elaborating, and a twelfth for Cabal's `LocalBuildInfo`. Its value is the configured units and their edges, and it reads the resolution (TASK-57), the registers and the models of the pinned revisions.

Reading the pinned `.cabal` files is a fortieth of it, the package model parsing them: a pinned revision's model is a function of its hash, and storing it in the derived index (`DESIGN.md` §16, item 18) parses none.

A stage is not wrapped in a task while its code still reads the file system by itself: it lands as the inherited code of the stage is replaced by Lattice's own, written as tasks.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The configured target graph is a task whose value is the configured units and their edges
- [ ] #2 It reads the resolution, the registers and the models of the pinned revisions as inputs
- [ ] #3 `ProjectPlanning` builds no configured unit
- [ ] #4 The oracle (TASK-55) covers its inputs
- [ ] #5 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [ ] #6 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
