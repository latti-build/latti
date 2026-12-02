---
id: TASK-58
title: The configured target graph is a planning task
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T06:05:02Z'
labels:
  - planning
  - project
milestone: m-7
dependencies:
  - TASK-57
  - TASK-158
  - TASK-162
priority: medium
type: enhancement
ordinal: 126000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The configured target graph (`DESIGN.md` §8: the configured units and their edges) is made on every run, by `Latti.Unit.Make` from the resolution, in IO, with no key and no trace. Resolving and making the units is a tenth of the allocation of a no-op `latti build` (`latti/README.md`, "Planning runs whole on every invocation"); and no later stage can be a task while the units it reads are not a task's value.

As a task the stage reads the resolution, the toolchain (the probe, `Latti.Resolution`'s `Probe`), the configuration register and the models of the pinned revisions, and its value is the configured units. A pinned revision's model is a function of its hash; reading the pinned `.cabal` files is a fortieth of the run, and whether the derived index stores the model is undecided (TASK-104), which changes where that input is read from and nothing else here.

A kept value needs a codec (`Latti.Engine.Task`'s `Codec`; the stages kept so far use `Data.Binary`), and the configured unit (`Latti.Unit`) has none. The database is a cache, so the format need not last, and the shortest path is taken. The types carried over from cabal-install (`PackageLocation`, `HashValue`, `ConfiguredId`, `ComponentDeps`, `OptionalStanzaMap`, `ModuleShape`, `PathTemplate`) derive `Generic` already, so each takes a `Binary` instance of one line, and none is worth replacing first; `Cabal-syntax`'s types have theirs. What costs is what is large or Lattice's own, and each of these may be derived when a unit is read instead of kept: the bytes of the package's `.cabal` file (`unitCabalFile`), which the build, the export and the lock read and a planning input already holds; the rendered `PackageDescription` (`unitDescription`), which only the provider and the `pkg-config` query read, and which is rendered from the unit's model; and the configured model itself (`unitModel`, `Latti.PackageDescription.ConfiguredPackage`), a function of the pinned revision's model and the unit's flags, whose codec would be one for every type of `latti-package`. Which of the three is kept and which derived is chosen by what is less code and fewer bytes read on a run that changes nothing. A field that is derived is derived when it is asked for: reading the kept units renders no description and configures no model that the run does not use.

Here the stage is one task, whose value is every unit: a change to any of its inputs makes all of them again. A task per package, so that a change to one package configures that package and its dependents alone, is TASK-171.

Depends on TASK-57: the stage reads the resolution as a key.
Depends on TASK-158: the stage's value is the configured units, and nothing past planning may still need the inherited plan.
Depends on TASK-162: the units are made by Lattice's own code and are Lattice's values, which is what a kept value serialises.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The configured units and their edges are a kept planning task's value, computed from the resolution, the toolchain, the configuration register and the models of the pinned revisions, and a no-op run computes no task of the stage
- [ ] #2 The units a second run reads from the planning database give the plan that a run with no traces gives, on this repository and on every `latti-projects` fixture, a Backpack unit, a Configure unit and a Custom unit among them
- [ ] #3 The oracle in `latti-projects` changes a flag in the project file's `constraints:`, and the plan brought up to date equals the plan made with no traces
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
