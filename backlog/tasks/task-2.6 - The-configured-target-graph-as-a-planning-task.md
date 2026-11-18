---
id: TASK-2.6
title: The configured target graph as a planning task
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - project
dependencies:
  - TASK-2.1
  - TASK-2.5
parent_task_id: TASK-2
priority: high
type: enhancement
ordinal: 16000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The configured target graph as a task, over Lattice's own configured unit (TASK-2.1), in place of `ProjectPlanning`'s: a tenth for resolving and elaborating, a twelfth for Cabal's `LocalBuildInfo`. Its value is the configured units and their edges, and it reads the resolution (TASK-2.5), the registers and the models of the pinned revisions.

Reading the pinned `.cabal` files is a fortieth, the package model parsing them: a pinned revision's model is a function of its hash, and storing it in the derived index (`DESIGN.md` §16, item 18) parses none.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The configured target graph is a task whose value is the configured units and their edges
- [ ] #2 It reads the resolution, the registers and the models of the pinned revisions as inputs
- [ ] #3 `ProjectPlanning` builds no configured unit
- [ ] #4 The oracle (TASK-2.3) covers its inputs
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
