---
id: TASK-53
title: Lattice's own configured unit
status: Done
assignee:
  - '@claude'
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T13:21:07Z'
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
- [x] #1 A configured unit is Lattice's own value, a function of the resolved plan and the configured package models, in place of `ElaboratedConfiguredPackage`
- [x] #2 The unit ids stay exactly as they are
- [x] #3 It holds its modules, sources and options as data, with rooted paths (`DESIGN.md` §8)
- [x] #4 The analysis renders each command from it, in place of a `GhcOptions` made for each action
- [x] #5 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [x] #6 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes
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

After the three steps (the step 3 executable), measured like for like in one sitting against the baseline executable, in the same built copy of the project, no-op runs with `--offline --locked`, three runs each, all within 0.03%:
- `latti build latti:exe:latti`: 4,168,837,899 instructions:u before, 4,138,839,346 after (0.7% fewer); 1,232,189,328 bytes allocated before, 1,220,646,872 after (0.9% less); maximum residency 53.7 MB and 53.6 MB
- `latti build`: 8,792,387,218 instructions:u before, 8,714,207,846 after (0.9% fewer); 2,594,095,008 bytes allocated before, 2,576,188,240 after (0.7% less); maximum residency 111.5 MB and 109.7 MB

The baseline's `latti build` reads 1.3% more instructions here than in the first measurement (8.68e9): the cache had grown between the two sittings. The comparison is the one made in one sitting.

The three steps are done (TASK-53.1, TASK-53.2, TASK-53.3), each its own change, each with the exports byte-identical against main at de6adc6 (`bootstrap/export-diff.sh`, 9 projects), `cabal build all` and `cabal test all` (14 suites), `latti-projects` (8 fixtures) and the bootstrap fixpoint with the export rewritten. Beyond the fixtures, haskell-language-server 2.15.0.0 (341 units, 4,104 edges) exports identically, JSON and Ninja. `DESIGN.md` is unchanged: the task builds what §8 has. `latti/README.md` says what `latti` does now.

Criterion 1 is left unchecked for a decision. The unit is in place of `ElaboratedConfiguredPackage` for everything after planning. The inherited planner still works on its own node, and three readers of the plan before it is pruned still hold it: `Latti.Locking` (the lock written from the plan), `Latti.Targets` (target selection) and `Latti.Run`'s choice of a default executable; `Latti.Unit.Planned` reads the unit off the node. I took that boundary from TASK-58, whose criterion is that `ProjectPlanning` builds no configured unit, and from TASK-57, where the lock is written from the resolution. If the criterion means those three readers too, they are what is left.

What the unit does not hold as its own data: how its components are linked (the units each sees, with renamings) and its registration records come from Cabal's Backpack configure and the `LocalBuildInfo` of `Latti.Provider`, which stay, over the rendered description the unit carries for them. A component's steps still spell their paths (TASK-48).

Criterion 1: the boundary is confirmed by the user on 2026-11-24. The unit is in place of the planner's node for everything after planning; the planner, `Latti.Locking`, `Latti.Targets` and `Latti.Run`'s choice of a default executable keep the node until TASK-57 and TASK-58.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Lattice's own configured unit, in three changes (TASK-53.1, TASK-53.2, TASK-53.3).

`Latti.Unit` is the configured unit of `DESIGN.md` §8: its identity, source, phases, profile, edges and targets, what the analysis reads of its package, and its components as data from the configured package model, with rooted paths. `Latti.Unit.Planned` reads it off a node of the pruned plan, and everything after planning reads the unit: the concrete plan, the providers, the analysis, the exports, the build, `latti run` and `plan.json`. The analysis renders each GHC command from the unit's component in one place (`Latti.Analysis.Ghc`), and the inventory, the generated files and the preprocessors' invocations read the unit too; `GhcOptions` is deleted.

What stays inherited: the planner works on its own node, with the lock, target selection and the default executable reading the plan before it is pruned (TASK-57, TASK-58); Cabal's Backpack configure and the `LocalBuildInfo` of `Latti.Provider` give the links and the registration records, over the rendered description the unit carries for them; a component's steps still spell their paths (TASK-48).

Unit ids are unchanged. Exports byte-identical against main at de6adc6 on the 9 projects and on haskell-language-server 2.15.0.0 (341 units); 14 test suites, 8 `latti-projects` fixtures and the bootstrap fixpoint pass. A no-op `latti build latti:exe:latti` reads 0.7% fewer instructions and allocates 0.9% less; a no-op `latti build`, 0.9% and 0.7%.
<!-- SECTION:FINAL_SUMMARY:END -->
