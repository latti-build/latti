---
id: TASK-178
title: One directory listing for the inventory and the engine's inputs
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T04:49:20Z'
labels:
  - no-op
  - engine
dependencies: []
type: enhancement
ordinal: 127500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
For each workspace unit the engine's check walks the whole of its package directory, but the build directory and the directories whose name starts with a dot (`Latti.Build.localSourceInputs`, `sourceTree`): every file there is an input of the unit's edges that read files they neither name nor discover, a preprocessor, a configure script, a Setup phase. That was 484 directory reads and 1,072 stats for a no-op `latti build latti:exe:latti`. The planner reads directories of the same packages for its inventory: `Latti.Analysis.Listing` lists a component's source directories, and the directories below them that a module's name reaches, once for the whole graph. The two share nothing: a source directory is listed for the inventory and walked again by the engine's check.

One listing of a directory, read once a run, is to serve both readers. The engine still walks what no inventory lists, the rest of the package directory.

Who benefits: every run that changes nothing, whose cost is the check (TASK-70 and TASK-73 are about the same check).

A unit's analysis as a planning task (TASK-59) makes a listing an input of planning, checked on a run that analyses nothing. Taken after it, this shares the listing that check reads; taken before, the one the inventory reads: an order, not a dependency.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A directory of a workspace package is listed once a run, for the planner's inventory and for the engine's inputs
- [ ] #2 The engine's check finds what it found: after a file is added, changed or removed anywhere under a workspace package's directory, the next build runs the edges that read the directory whole, and a test covers a file in a source directory and one outside every source directory
- [ ] #3 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after on this repository, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes with the index state
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
