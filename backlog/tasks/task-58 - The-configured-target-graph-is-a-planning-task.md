---
id: TASK-58
title: The configured target graph is a planning task
status: Done
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T08:20:24Z'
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
- [x] #1 The configured units and their edges are a kept planning task's value, computed from the resolution, the toolchain, the configuration register and the models of the pinned revisions, and a no-op run computes no task of the stage
- [x] #2 The units a second run reads from the planning database give the plan that a run with no traces gives, on this repository and on every `latti-projects` fixture, a Backpack unit, a Configure unit and a Custom unit among them
- [x] #3 The oracle in `latti-projects` changes a flag in the project file's `constraints:`, and the plan brought up to date equals the plan made with no traces
- [x] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Choices the description leaves to the implementation, by its rule (less code, fewer bytes read on a run that changes nothing):
- Kept: the units without the three fields, each package's model once (the model has a Binary instance already, for the workspace stage), and the bytes of its .cabal revision once. Reading them from the index instead would parse every pinned file on every run, as today.
- Derived when a unit is read, once per package and shared by its units, and only when asked for: the configured model (the model configured for the unit's flags, the platform and the compiler) and the rendered PackageDescription.
- The three fields become one field of the unit, of a type that is a parameter: a unit as planning keeps it has none, so its serialised form is the generic one and no field can be left out of it. The three accessors keep their names.
- No lazily decoded blobs: the kept value is decoded whole when it is read, and the cost is measured with noop-bench before anything is added for it.

Steps:
1. Serialised forms: one-line Binary instances for the inherited types a unit holds, in their own modules; Latti.Path and Latti.Root; Latti.Unit.
2. Latti.Unit: the three fields in one record, the unit parameterised by it. No behaviour change; export-diff.
3. Latti.Unit.Kept: the configured target graph as it is kept (installed packages, per package its model, its file's bytes and its units, the namespaces, the warnings), to and from the plan.
4. Latti.TargetGraph: planning's third stage, keys over the first two stages' keys: a register for the package options, and the task, two rounds like resolution's (the lock names the pins). Pure: Latti.Unit.Make run with runLogProgressPure; a failure is the task's value, with its message.
5. ProjectPlanning: with a lock that fits, the units come from the task; with no lock or one solved around, they are made as today, through the same kept form so that both paths give one plan. Planning is kept after the stage.
6. latti-projects: PlanAfterEdit for a flag in constraints: that leaves the lock fitting (splitmix +optimised-mixer), and a step that a second run computes no planning task.
7. export-diff OLD NEW, noop-bench OLD NEW, latti/README.md ("Planning runs whole", the module table), the Definition of Done.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Built as planned (steps 1 to 7). What was found on the way:

- The kept value: `Latti.Unit.Kept.KeptGraph` holds the installed packages, each source package once (its model, its revision's bytes, its units as `UnitOf ()`), the namespaces and the warnings. `keptPlan` makes one `CabalFile` a package, shared by its units and lazy: the configured model and the rendered `PackageDescription` are made when a reader asks. The planning database of this repository is 2.5 MB with the graph (0.9 MB without).
- Both paths give one plan: with a lock that fits the command fetches the task; with no lock, or solving around one, it calls the task's function (`configuredGraph`) on the solver's plan and reads the result through `keptPlan` too. Nothing of a solved graph is kept; the run after the lock is written computes it.
- The task needs a register of its own, the package options (per-component flag, the options for every package, the workspace packages and each named package), digested by `show` like the configuration.
- What does not move the exports: `sh bootstrap/export-diff.sh OLD NEW`: 'no difference in the exports of 10 projects'. On this repository, `latti plan --locked` as JSON and as Ninja is byte-identical read from the kept database and with the database removed.
- Measured (`sh bootstrap/noop-bench.sh OLD NEW`, 10 runs, machine under load so wall times are noisy): `latti build latti:exe:latti` 4.69 -> 4.43 billion instructions, 1.43 -> 1.27 GB allocated, maximum residency 71 -> 90 MB; `latti build` 9.52 -> 9.28 billion, 2.86 -> 2.68 GB, residency 138 -> 132 MB.
- Deserialisation and derived values, checked rather than assumed: the pkg-config query reads every unit's description on every run, which would force every package's derived values. A throwaway build that skips it allocates the same (1.25 GB and 2.67 GB both ways), because the analysis reads the descriptions of the closure anyway; so nothing was added for it. It becomes worth recording the pkg-config names in the kept graph once analyses are kept (TASK-59), when a no-op run stops reading descriptions.
- A change in what `--verbose` prints: the debug trace of making the units (each package's component graph, the included and linked forms of mix-in linking, about 3,300 lines here) is not part of the kept value and is not printed any more, with or without a lock. Warnings are part of the value and are printed on every run. `renderUnitPlan` is still logged.
- TASK-59: one task holds the whole graph, so an analysis keyed by a unit needs a key that projects one unit out of it (a computed key over `Graph`), for the cutoff to be per unit.
- `mise` does not start in the agent's sandbox (read-only `mise.local.toml`); the scripts were run directly: `sh bootstrap/export.sh`, `sh bootstrap/check.sh`, `sh bootstrap/export-diff.sh`, `sh bootstrap/noop-bench.sh`.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The configured target graph is planning's third stage with a lock: one kept planning task (`Latti.TargetGraph`, key `target-graph`) whose value is every configured unit and edge of the lock's resolution, in the session and database of the two stages before it. A run over a lock, a workspace, a toolchain and a configuration that stand computes no planning task and reads no pinned release.

What changed:
- `Latti.Unit`: what a unit has of its package's `.cabal` file is one field, `CabalFile`, the parameter of `UnitOf`; `Unit = UnitOf CabalFile`, and `UnitOf ()` has a generic `Binary` form (instances added for the types it holds).
- `Latti.Unit.Kept`: the graph as kept (each package's model and revision once, its units without their `CabalFile`), and `keptPlan`, which makes the configured model and the `PackageDescription` lazily, once a package.
- `Latti.TargetGraph`: the stage's keys over `Latti.Resolution`'s, the package-options register, the task, and `configuredGraph`, which the command also calls on a plan the solver made, so both paths give one plan.
- `ProjectPlanning`: `phaseElaboratePlan` is gone; planning is kept after the graph is made.
- `latti-projects`: `PlanningStands` (a second run says it computed no planning task) on with-split, backpack, configure, custom and hooks; the oracle for a manual flag set in `constraints:` with a lock that still fits.
- `latti/README.md`: what planning keeps, the stage, the measured no-op, the module table. The bootstrap export is rewritten for the two new modules.

Evidence: `cabal build all` with no warnings; `cabal test all` exit 0; `cabal run latti-projects` ok on all nine fixtures; `sh bootstrap/check.sh`: 'is the fixpoint'; `sh bootstrap/export-diff.sh OLD NEW`: 'no difference in the exports of 10 projects'; this repository's JSON and Ninja plans byte-identical from the kept database and from nothing. No-op: about 6% fewer instructions and 6 to 11% less allocation (notes).

Not done here, by decision: the debug trace of making the units is no longer printed (notes); the graph of a solved resolution is not kept.
<!-- SECTION:FINAL_SUMMARY:END -->
