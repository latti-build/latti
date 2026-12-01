---
id: TASK-58
title: The configured target graph is a planning task
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-01T14:32:13Z'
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
The configured target graph (`DESIGN.md` §8: the configured units and their edges) is made in IO on every run, by the inherited `ProjectPlanning` and then converted to Lattice's configured units (`Latti.Unit`). Resolving and elaborating is a tenth of the allocation of a no-op `latti build`, and Cabal's `LocalBuildInfo` for each unit a twelfth (`latti/README.md`, "Planning runs whole on every invocation"); and no later stage can be a task while the units it reads are not a task's value.

As tasks the stage reads the resolution, the toolchain (the probe, `Latti.Resolution`'s `Probe`), the configuration register and the models of the pinned revisions, and each package's units are the value of a task of their own, so that a change to one package configures that package and its dependents and no other. A pinned revision's model is a function of its hash; reading the pinned `.cabal` files is a fortieth of the run, and whether the derived index stores the model is undecided (TASK-104), which changes where that input is read from and nothing else here.

The inherited elaboration makes every package's units in one pass, over a context that reads the whole solver plan, and its node is cabal-install's, about ninety fields: kept tasks per package around it would serialise that node and split a context that TASK-162 removes. So the tasks are per package over Lattice's own construction of the units, and their values are Lattice's units.

Depends on TASK-57: the stage reads the resolution as a key.
Depends on TASK-158: the stage's value is the configured units, and nothing past planning may still need the inherited plan.
Depends on TASK-162: the units of one package are made by Lattice's own code, from that package's resolution, its configuration, its model and its dependencies' units, which is what a task per package computes.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The configured units and their edges are a kept planning task's value, computed from the resolution, the toolchain, the configuration register and the models of the pinned revisions, and a no-op run computes no task of the stage
- [ ] #2 A change to one package's flags configures that package's units and their dependents again, and no other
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
