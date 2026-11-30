---
id: TASK-58
title: '`ProjectPlanning` builds no configured unit'
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:11:39Z'
labels:
  - planning
  - project
dependencies:
  - TASK-57
priority: medium
type: enhancement
ordinal: 126000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The configured target graph (`DESIGN.md` §8: the configured units and their edges) is made by the inherited `ProjectPlanning`: the component graph, Cabal's Backpack configure and the unit ids' hashes, over cabal-install's `ElaboratedConfiguredPackage`, in IO on every run. Each node is then turned into Lattice's configured unit (`Latti.Unit`, made by `Latti.Unit.Planned`), which is all that anything after planning reads. Resolving and elaborating is a tenth of the allocation of a no-op `latti build`, and Cabal's `LocalBuildInfo` for each unit a twelfth (`latti/README.md`, "Planning runs whole on every invocation"); and no later stage can be a task while the units it reads are not a task's value.

As a task the stage reads the resolution, the registers and the models of the pinned revisions, and its value is the units and their edges. A pinned revision's model is a function of its hash; reading the pinned `.cabal` files is a fortieth of the run, and whether the derived index stores the model is undecided (TASK-104), which changes where that input is read from and nothing else here.

It is coarse, and is taken in parts when it is picked up. The parts in sight, each with the exports as its oracle: the component graph of a package made from the package model, in place of Cabal's; the unit ids hashed by Lattice's own code over the same inputs, so that no id moves; mix-in linking and instantiation for a Backpack package (the `backpack` fixture); target selection and the writing of the lock reading the units, not the planner's node; and the stage as a planning task over those. `latti/README.md` ("The inherited code reads the model through a rendered description") cites this task for the planner's node.

Depends on TASK-57: the stage reads the resolution as a key.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `ProjectPlanning` builds no configured unit: the configured units and their edges are made by Lattice's own code from the resolution, the registers and the models of the pinned revisions
- [ ] #2 The configured target graph is a planning task's value, and a no-op run computes no task of the stage
- [ ] #3 A change to one package's flags configures that package's units and their dependents again, and no other
- [ ] #4 The oracle in `latti-projects` changes a flag in the project file's `constraints:`, and the plan brought up to date equals the plan made with no traces
- [ ] #5 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
