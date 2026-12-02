---
id: TASK-59
title: A unit whose inputs stand is not analysed again
status: In Progress
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T09:11:31Z'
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
A unit's analysis (`DESIGN.md` §8: its provider and its actions) is made by `Latti.Export` and `Latti.Analysis` in IO, for every unit on every run: making the action graph is seven-tenths of the allocation of a no-op `latti build` (`latti/README.md`, "Planning runs whole on every invocation"). An edit to one package analyses every unit again.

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

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
AWAITING REVIEW: the plan has architecture decisions (D1 to D5 below); nothing is implemented.

What the code does today (read 2026-12-02):
- `Latti.Export.unitGraph` makes one unit's `(UnitGraph FilePath, Provided)` in IO, folded over the pruned plan's units in dependency order (`unitsGraph`); a dependency reaches its dependents as records, through the lazy `Providers` map, and as files, through the `Done` accumulator of each unit's `Provided`.
- Reads of the file system while the graph is made, beyond the ones the criteria name: the search for each `install-includes` header (`findFirstFile`), the `data-files` globs (`matchDirFileGlob`, recursive), whether a tarball ships `dist/build` (`doesDirectoryExist`), whether each build target of a whole-package unit is a file (`checkTargetExistsAsFile`, relative to the process's directory), and for a Configure unit whether `configure` exists, the configuring of `gcc`, `g++` and `sh`, the environment, and the listing and read of the `.buildinfo`.
- `Edge`, `Command`, `Run`, `Program`, `Arg`, `Piece` and `Discovered` are plain data with no instances. `UnitBuild` holds Cabal's flag records, which have no `Binary`; `ConcreteUnit` holds the unit.

Decisions, each with the recommendation:
D1. What is kept of an analysis: the unit's edges, its outputs, its test stamps, what it provides (`Provided`) and its provider's records, each with a generic `Binary`. Not the `ConcreteUnit` nor the `UnitBuild`: both are functions of the configured unit, the layout and the build-time settings, made again each run, so Cabal's flag records need no codec. The edges hold absolute paths, so the project root and the layout are registers the task needs.
D2. How the reads become inputs: the inventory is written over a small type of reads (a directory's listing, a file's bytes, whether a path is a directory) and has no IO of its own; the task answers each batch of reads with a round of needs over `Listing` and `FileContents` keys (`listingSource`, `fileSource`). The rounds are as deep as the paths, since a listing names the directory below it (`DESIGN.md` §8: 'where a directory names a file in it'). The alternative, declaring every directory from the unit before any is read, cannot cover the `data-files` globs or the search for a name that differs in case.
D3. The inherited helpers that read (`findFirstFile`, `matchDirFileGlob`, `checkTargetExistsAsFile`) are replaced by Lattice's own over listings, with Cabal's glob rules; the oracle is the exports not moving, and a test over the fixtures' `data-files`.
D4. A unit's programs: the search of `PATH` for the programs it requires and the plan does not build is an input like the toolchain's installation, digested by where the search finds each, with the configured programs as its value.
D5. Keys: `Unit uid`, a computed key that reads one unit out of `Graph` (TASK-58), so that an analysis stands when its own unit does; `Analysis uid`, kept, needing its unit, the analyses of its dependencies, the registers (layout, build-time settings, the toolchain's probe, what pkg-config says) and its reads. The command fetches `Analysis` for each unit of the pruned plan and assembles the `Graph`.

Slices, each committed with the exports unmoved (`sh bootstrap/export-diff.sh OLD NEW`):
1. Instances and the kept form (D1), with a round trip checked in a test.
2. The inventory over reads (D2, D3), still run in IO by one interpreter; no behaviour change.
3. `unitGraph` as a function of its unit, its dependencies' analyses and its reads, with no `Done` fold and no shared `Listings`.
4. The keys (D4, D5) in `Latti.TargetGraph`'s key space, the command fetching them; Setup units (`Setup.hs`, `Setup.lhs` as inputs) and Configure units (the `.buildinfo` as an input, the script run where it is).
5. `latti-projects`: the oracle for a source file added where a module is looked for; a no-op run of `configure` neither runs the script nor analyses the unit; `PlanningStands` then covers the analyses.
6. `latti/README.md`, the measurement (`sh bootstrap/noop-bench.sh OLD NEW`), the Definition of Done.

Size: this is more than one session of work (the inventory and `Latti.Export`'s per-unit code are about 2,500 lines). It does not cut into outcomes that merge alone by kind of unit, since a dependent's task needs its dependencies' analyses as keys; the slices above are steps of one outcome.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
From TASK-58: the graph is one kept value (`Graph` in `Latti.TargetGraph`); the pkg-config query reads every unit's description on every run, which costs nothing while the analysis reads them too and is worth removing once analyses are kept (record the names in the kept graph).

From TASK-153: the planning database drops a kept key once no kept trace needs it, and keeps a key that no trace ever needed, since the command fetches it. An analysis the command fetches for each unit of the pruned plan is such a key: the analysis of a unit id that has left the plan would stay for good. It is dropped only if a kept task needs the analyses (the build graph of TASK-60), or if the key space says which unit ids exist.
<!-- SECTION:NOTES:END -->
