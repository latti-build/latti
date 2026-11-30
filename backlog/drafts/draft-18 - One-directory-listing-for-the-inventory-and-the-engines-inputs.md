---
id: DRAFT-18
title: One directory listing for the inventory and the engine's inputs
status: Draft
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:14:18Z'
labels:
  - no-op
  - engine
dependencies: []
type: enhancement
ordinal: 142000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
For each workspace unit the engine's check walks the whole of its package directory, but the build directory and the directories whose name starts with a dot (`Latti.Build.localSourceInputs`, `sourceTree`): every file there is an input of the unit's edges that read files they neither name nor discover, a preprocessor, a configure script, a Setup phase. That was 484 directory reads and 1,072 stats for a no-op `latti build latti:exe:latti`. The planner looks in directories of the same packages for its inventory: a component's source directories, which are part of that tree and not the whole of it. One listing of a directory, an input of planning, is to serve both readers.

Waits for TASK-137: until a component's inventory reads the listings of its source directories, there is no listing to share. Written as a task then, with which directories the engine still walks beyond the ones the inventory lists.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A directory of a workspace package is listed once a run, for the planner's inventory and for the engine's inputs
- [ ] #2 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after on this repository, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes with the index state
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
