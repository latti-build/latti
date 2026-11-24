---
id: TASK-59
title: A unit's analysis as a planning task
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:42Z'
labels:
  - planning
dependencies:
  - TASK-53
  - TASK-58
priority: high
type: enhancement
ordinal: 127000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The inventory of a component's sources (`Latti.Analysis.Sources`) comes from the listings of its source directories, as inputs, in place of a `doesFileExist` per candidate: the planner looks 6,155 module files up for `latti:exe:latti`, 5,394 of which find nothing. The other reads of an analysis become inputs: an `.hsc` source's text for `#def`, `Setup.hs` or `Setup.lhs`, what `pkg-config` says.

One task per configured unit, its value the unit's provider and actions, so that units that do not depend on each other are analysed in parallel. Its function is the one the session's step 3 factors out of `Latti.Export.inLibraryGraph` (TASK-78), whichever lands first.

A Configure unit is the exception: its script runs while the graph is made (`latti/README.md`), which no task can do. It stays outside the tasks until its provider carries the `.buildinfo` as an artifact (`DESIGN.md` §8) or programs at analysis time are settled (TASK-96).

The engine's check walks the same source directories for its inputs; one listing is to serve both (TASK-74).

A stage is not wrapped in a task while its code still reads the file system by itself: it lands as the inherited code of the stage is replaced by Lattice's own, written as tasks.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A component's inventory comes from the listings of its source directories, as inputs, with no `doesFileExist` per candidate
- [ ] #2 The other reads of an analysis are inputs: an `.hsc` source's text for `#def`, `Setup.hs` or `Setup.lhs`, what `pkg-config` says
- [ ] #3 One task per configured unit, its value the unit's provider and actions; units that do not depend on each other are analysed in parallel
- [ ] #4 A Configure unit stays outside the tasks, and the code says why
- [ ] #5 The oracle (TASK-55) adds a source where a module is looked for
- [ ] #6 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [ ] #7 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
