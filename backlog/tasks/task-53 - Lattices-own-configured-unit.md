---
id: TASK-53
title: Lattice's own configured unit
status: In Progress
assignee:
  - '@claude'
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T09:24:14Z'
labels:
  - planning
  - project
dependencies: []
priority: high
type: enhancement
ordinal: 121000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The planner configures every package with the package model, but still builds each node with `ProjectPlanning`'s elaboration (the component graph, Cabal's Backpack configure and linking) over the `PackageDescription` rendered from it (`latti/README.md`). Lattice's own configured unit is made from the resolved plan and the configured package model, in place of `ElaboratedConfiguredPackage`.

It is plain code and needs no task to be written, and it comes first among the `planning` tasks: done late, whatever was built on the inherited node is done over. Everything that reads a unit is written against it: the analysis, the session's unit files (TASK-80) and the stages as tasks (TASK-58, TASK-59). It is also what the target-level record would print (TASK-105), which is not built here.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A configured unit is Lattice's own value, a function of the resolved plan and the configured package models, in place of `ElaboratedConfiguredPackage`
- [ ] #2 The unit ids stay exactly as they are
- [ ] #3 It holds its modules, sources and options as data, with rooted paths (`DESIGN.md` §8)
- [ ] #4 The analysis renders each command from it, in place of a `GhcOptions` made for each action
- [ ] #5 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [ ] #6 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes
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
Scope. The configured unit takes the inherited node's place for everything after planning: the concrete plan, the providers, the analysis, the exports, the build, `latti run` and `plan.json`. `Distribution.Client.ProjectPlanning` keeps `ElaboratedConfiguredPackage` as its own working value, with the three readers of the plan before it is pruned (the lock written from the plan, target selection, pruning), until resolution and the configured target graph are tasks (TASK-57, TASK-58: "`ProjectPlanning` builds no configured unit" is TASK-58's criterion). Cabal's Backpack configure and the `LocalBuildInfo` of `Latti.Provider` stay, and read the rendered description (`latti/README.md`). The analysis keeps handing `componentNodes` paths as it does today; making them rooted through the graph is TASK-48.

The unit (`Latti.Unit`) is a function of a node of the pruned plan and the package model configured for it: its identity (unit id, component id, package, one component or the package whole, flags, instantiation), its source, how its phases run, the options its profile gives it, its edges (libraries, build tools, setup), what the invocation asks of it, and its components. A component holds the model's fields for it, joined: modules, source directories, language and extensions, the options of each tool, the C and other sources, with every path rooted at the package's sources. What Backpack's configure links (the unit ids a component sees, with their renamings) is read from the inherited configure, as data of Lattice's own.

Steps, each ending with the build, the tests and `export-diff` against the executable built before the task:
1. TASK-53.1: the unit type, made from the pruned plan; the concrete plan holds units; every reader after planning reads the unit.
2. TASK-53.2: a unit's components as data, and the GHC commands rendered from them: `Latti.Analysis.Compile`, `ExtraSources`, `Link` and `Component` read the unit, and no `GhcOptions` is made. While it is written, both renderings run and a difference is an error; the old one is removed in the same step.
3. TASK-53.3: the rest of the in-library analysis reads the unit: the inventory, the generated files, the preprocessors' invocations.
4. Measure a no-op `latti build latti:exe:latti` and a no-op `latti build` against the baseline (instructions and allocation), update `latti/README.md`, and run the Definition of Done.

Baseline: the executable of main at de6adc6, built with cabal, and a copy of the project built with it for the no-op runs.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Baseline, main at de6adc6 built with cabal, in a copy of the project built by it (124 units), no-op runs with `--offline --locked`, second and third of three:
- `latti build latti:exe:latti`: 4,164,615,339 and 4,166,468,949 instructions:u; 1,232,132,528 bytes allocated; 41.0 MB maximum residency
- `latti build`: 8,680,516,602 and 8,680,420,907 instructions:u; 2,594,038,288 bytes allocated; 84.7 MB maximum residency
<!-- SECTION:NOTES:END -->
