---
id: TASK-172
title: Units that do not depend on each other are analysed concurrently
status: To Do
assignee: []
created_date: '2026-12-02T04:00:09Z'
updated_date: '2026-12-02T09:11:32Z'
labels:
  - planning
  - engine
dependencies:
  - TASK-59
type: enhancement
ordinal: 128600
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
With a unit's analysis a planning task (TASK-59), a run that has analyses to make still makes them one after another: the first plan of a project, or the plan after an edit to a `.cabal` file that many units depend on. Making the action graph is seven-tenths of the allocation of a no-op `latti build` while every run makes it (`latti/README.md`, "Planning runs whole on every invocation"), and a first run goes on paying all of it.

The analyses of units that do not depend on each other can be made at the same time once nothing they share stops them: the logger, the reads of the file system, and whatever state the inherited code under `Latti.Provider` holds.

Who benefits: the first plan of a project, and every plan after a change near the bottom of the graph.

Depends on TASK-59: an analysis is a task the engine can fetch, one per unit.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Units that do not depend on each other are analysed at the same time, within the run's `-j`
- [ ] #2 A first `latti plan` of this repository, with no planning database, is measured before and after by wall time, and the numbers are in the notes with the index state
- [ ] #3 The plan is the plan made one unit at a time, and planning's messages do not interleave within a line
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
