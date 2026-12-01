---
id: TASK-59
title: A unit whose inputs stand is not analysed again
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-01T14:32:13Z'
labels:
  - planning
milestone: m-7
dependencies:
  - TASK-58
  - TASK-137
priority: medium
type: enhancement
ordinal: 127000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A unit's analysis (`DESIGN.md` §8: its provider and its actions) is made by `Latti.Export` and `Latti.Analysis` in IO, for every unit on every run, one unit after another: making the action graph is three-fifths of the allocation of a no-op `latti build` (`latti/README.md`, "Planning runs whole on every invocation"). An edit to one package analyses every unit again, and units that do not depend on each other wait for each other.

As one planning task per configured unit, an analysis is computed again only when the unit or something it read changed, and the engine fetches the analyses of independent units together. For that every read of an analysis is an input: the listings of the unit's source directories, which the inventory reads (TASK-137); an `.hsc` source's text, for `#def`; whether the package has a `Setup.hs` or a `Setup.lhs`; what `pkg-config` says.

The task's function takes a unit, its providers and its programs to the unit's setting (`Latti.Analysis.Setting`) and, per component in build order, the component as the unit holds it and as it is linked, its inventory and its actions. `Latti.Export.inLibraryGraph` makes that list inline today, and the editor's session reads the same list.

A Configure unit stays outside the tasks: its script runs while the graph is made (`latti/README.md`), which no task can do. The design has no such unit: no program runs before the graph exists, the script is an action and nothing else, and no planning task fetches an action's output (`DESIGN.md` §8, §11), so every unit's analysis is a planning task of the engine as it is. What keeps `latti`'s Configure unit outside is how its actions take what the `.buildinfo` adds once the script runs only as an action, which is undecided (TASK-136); the criterion on the Configure unit holds until that is answered and built.

Depends on TASK-58: an analysis reads its configured unit as a key.
Depends on TASK-137: the inventory reads listings, which are the inputs of an analysis.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 An analysis is one planning task per configured unit, its value the unit's provider and actions, and a no-op run computes none
- [ ] #2 After an edit to one workspace package's `.cabal` file, that package's units are analysed again; a unit whose own configured unit and whose dependencies' providers stand is not
- [ ] #3 The other reads of an analysis are inputs: an `.hsc` source's text for `#def`, `Setup.hs` or `Setup.lhs`, what `pkg-config` says
- [ ] #4 Units that do not depend on each other are analysed concurrently
- [ ] #5 A Configure unit stays outside the tasks, and the code says why
- [ ] #6 The oracle in `latti-projects` adds a source file where a module is looked for, and the plan brought up to date equals the plan made with no traces
- [ ] #7 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
