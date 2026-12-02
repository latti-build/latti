---
id: TASK-130
title: The build and the Ninja export take the analysis's graph as it is
status: To Do
assignee: []
created_date: '2026-11-30T09:05:05Z'
updated_date: '2026-12-02T03:59:20Z'
labels:
  - graph-constructor
  - no-op
milestone: m-9
dependencies:
  - TASK-48
type: enhancement
ordinal: 116300
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The graph is made once and its paths are converted four times. A unit's analysis spells each artifact as a `FilePath` (`Latti.Export.runAnalysisOf`); `planGraph` turns every path of the graph into an `OsPath`, in `IO`, on every run (`traverse fromFilePath`), and the engine's rules turn each into the engine's `Path`; `Latti.Build` spells a whole edge again to run it (`spelled`); and for the Ninja export `rootGraph` recovers the root of every path from the deepest root it lies under (`rootIn`), which is what `DESIGN.md` §8 (*paths are rooted*) says the export does not do. The edges `Latti.Export` writes by hand (a Setup unit's phases, the registration, a test run, fetch and unpack) are made from absolute `FilePath`s and rooted the same way.

It is also a cost of every run: making the engine's graph was a twelfth of the allocation of a no-op `latti build`, and resolving rooted paths to `String`s a twelfth to a fifteenth (`latti/README.md`, "Is it the design?": this repository, index state 2026-11-09T09:46:15Z). Those numbers predate the configured unit (TASK-53) and are retaken first.

The constructor already lets its consumer say what a rooted path is to it, each artifact's made once (`Latti.Analysis.Graph.runAnalysis`). So one analysis can give the build the engine's `Path` and the Ninja export the rooted path, with no `FilePath` between. The engine's keys stay absolute here; rooted keys are TASK-49.

The measurement is taken with the command TASK-166 adds, where it exists.

Depends on TASK-48: `rootIn` cannot go while a component's steps name their paths as `FilePath`s for `componentNodes` to root.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `rootGraph` and `rootIn` are gone from `Latti.Export`: the Ninja export renders the roots the analysis gave, and recovers none from where a path lies
- [ ] #2 A build's graph holds the engine's `Path` from the analysis on: `planGraph` converts no path with `fromFilePath`
- [ ] #3 No edge is converted whole to `FilePath`s to run it (`Latti.Build.spelled`): a path is spelled where a command is handed to `process` or to inherited code that takes a `FilePath`
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [ ] #5 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after on this repository, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes with the index state
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
