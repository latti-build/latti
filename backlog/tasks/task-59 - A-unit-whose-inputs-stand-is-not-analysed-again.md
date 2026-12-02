---
id: TASK-59
title: A unit whose inputs stand is not analysed again
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T06:05:01Z'
labels:
  - planning
milestone: m-7
dependencies:
  - TASK-58
priority: medium
type: enhancement
ordinal: 127000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A unit's analysis (`DESIGN.md` §8: its provider and its actions) is made by `Latti.Export` and `Latti.Analysis` in IO, for every unit on every run: making the action graph is three-fifths of the allocation of a no-op `latti build` (`latti/README.md`, "Planning runs whole on every invocation"). An edit to one package analyses every unit again.

As one planning task per configured unit, an analysis is computed again only when the unit or something it read changed. For that every read of an analysis is an input: the listings of the unit's source directories, which the inventory reads; an `.hsc` source's text, for `#def`; whether the package has a `Setup.hs` or a `Setup.lhs`; and a search of `PATH` for a `build-tools` program the plan does not build (`unitProgramDb`). What `pkg-config` says of the libraries a unit names is an input too, asked on every run as it is today (`queryPkgConfig`), so that it is never stale; a plan with no `pkgconfig-depends`, this repository's among them, asks nothing. Keeping the answers between runs is TASK-170.

The task's function takes a unit, its providers and its programs to the unit's setting (`Latti.Analysis.Setting`) and, per component in build order, the component as the unit holds it and as it is linked, its inventory and its actions. `Latti.Export.inLibraryGraph` makes that list inline today, and the editor's session reads the same list.

The task's value is kept, and little of it has a codec. A provider is a list of `InstalledPackageInfo`s, which `Cabal-syntax` serialises; an action does not serialise (`Latti.Action`, `Latti.Cmd`), and the value `Latti.Export` makes for a unit today (`UnitGraph`) also holds the unit's build settings as Cabal's `ConfigFlags`, `BuildFlags` and `TestFlags`. Which of these the kept value holds, and their codecs, are part of this task.

A Configure unit's script runs while the graph is made, when the unit's build directory does not exist (`Latti.Export.inLibraryGraph`, through `configureAction`), and the `.buildinfo` it wrote is found and read into the actions on every run. The design has no such unit: no program runs before the graph exists, the script is an action and nothing else, and no planning task fetches an action's output (`DESIGN.md` §8, §11). What keeps `latti`'s Configure unit apart is how its actions take what the `.buildinfo` adds once the script runs only as an action, which is undecided (TASK-136). Until that is answered and built, a Configure unit's analysis is a task like any other, with the `.buildinfo` an input of it, and the run of the script stays where it is, outside the tasks. A no-op run then neither runs the script nor analyses the unit, which a no-op build that plans nothing (TASK-60) needs on this repository, whose plan has `network`.

Analysing the units that do not depend on each other at the same time is TASK-172.

Depends on TASK-58: an analysis reads its configured unit as a key.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 An analysis is one planning task per configured unit, its value the unit's provider and actions, and a no-op run computes none
- [ ] #2 After an edit to one workspace package's `.cabal` file, that package's units are analysed again; a unit whose own configured unit and whose dependencies' providers stand is not
- [ ] #3 The other reads of an analysis are inputs: an `.hsc` source's text for `#def`, `Setup.hs` or `Setup.lhs`, and a search of `PATH` for a `build-tools` program the plan does not build; what `pkg-config` says of a unit's `pkgconfig-depends` is an input asked on every run
- [ ] #4 A Configure unit's analysis is a task too, with the `.buildinfo` its script wrote as an input: a no-op run of the `configure` fixture neither runs the script nor analyses the unit, and after the unit's build directory is deleted the script runs again while the graph is made
- [ ] #5 `latti/README.md` says that a Configure unit's script still runs outside the planning tasks, and why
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
