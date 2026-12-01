---
id: TASK-162
title: Configured units are made from the resolution by Lattice's own code
status: To Do
assignee: []
created_date: '2026-12-01T09:30:58Z'
updated_date: '2026-12-01T15:27:13Z'
labels:
  - planning
  - project
milestone: m-7
dependencies:
  - TASK-158
priority: medium
type: enhancement
ordinal: 126500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The configured units are made by the inherited `ProjectPlanning`: `elaborateInstallPlan` attaches cabal-install's layers to each package of the solver's plan (what the solver decided, the project's configuration applied to it, then per component its dependencies, its id and its linking) and gives an `ElaboratedInstallPlan` of `ElaboratedConfiguredPackage`s, about 3,000 lines with `ProjectPlanning.Types` and `InstallPlan`, which `Latti.Unit.Planned` then converts to Lattice's configured units (`Latti.Unit`). The resolution it starts from is a `SolverInstallPlan` built back from the resolution (`Latti.LockedPlan`) only so that this code can read it.

Who benefits: whoever works on planning, who then has one representation of a configured unit, made in one place from the resolution, the configuration and the package models (`DESIGN.md` §8); and every later change to how units are made, which no longer has to go through cabal-install's types.

It is large, and is taken in parts when it is picked up. The component graph, the unit ids, and Backpack's includes, linking and instantiation are tasks of their own (TASK-159, TASK-160, TASK-163, TASK-164, TASK-161), each replacing a piece inside the inherited elaboration; this task uses whichever of them stands and the inherited code for the rest.

Depends on TASK-158: the inherited plan's types can go only when nothing past planning reads them.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `ElaboratedConfiguredPackage`, `ElaboratedInstallPlan` and `ProjectPlanning`'s elaboration are gone from `latti`
- [ ] #2 The configured units and their edges are made by Lattice's own code from the resolution, the configuration and the models of the packages
- [ ] #3 The lock written for this repository and for every `latti-projects` fixture is byte-identical
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
