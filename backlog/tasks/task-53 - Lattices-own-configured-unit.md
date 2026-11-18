---
id: TASK-53
title: Lattice's own configured unit
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-18T09:40:00Z'
labels:
  - planning
  - project
dependencies: []
priority: high
type: enhancement
ordinal: 121000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The planner configures every package with the package model, but still builds each node with `ProjectPlanning`'s elaboration (the component graph, Cabal's Backpack configure and linking) over the `PackageDescription` rendered from it (`DESIGN.md` §17). Lattice's own configured unit is made from the resolved plan and the configured package model, in place of `ElaboratedConfiguredPackage`.

It is plain code and needs no task to be written, and it comes first among the `planning` tasks: done late, whatever was built on the inherited node is done over. Everything that reads a unit is written against it: the analysis, the session's unit files (TASK-80) and the stages as tasks (TASK-58, TASK-59). It is also what the target-level record would print (`DESIGN.md` §16, item 19), which is not built here.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A configured unit is Lattice's own value, a function of the resolved plan and the configured package models, in place of `ElaboratedConfiguredPackage`
- [ ] #2 The unit ids stay exactly as they are
- [ ] #3 It holds its modules, sources and options as data, with rooted paths (`DESIGN.md` §8)
- [ ] #4 The analysis renders each command from it, in place of a `GhcOptions` made for each action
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
