---
id: TASK-162
title: Configured units are made by Lattice's own code
status: In Progress
assignee:
  - '@claude'
created_date: '2026-12-01T09:30:58Z'
updated_date: '2026-12-01T22:40:24Z'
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
The configured units are made by the inherited `ProjectPlanning`: `elaborateInstallPlan` attaches cabal-install's layers to each package of the resolved plan (what the solver decided, the project's configuration applied to it, then per component its dependencies, its id and its linking) and gives an `ElaboratedInstallPlan` of `ElaboratedConfiguredPackage`s, about 3,000 lines with `ProjectPlanning.Types` and `InstallPlan`, which `Latti.Unit.Planned` then converts to Lattice's configured units (`Latti.Unit`).

Who benefits: whoever works on planning, who then has one representation of a configured unit, made in one place from the resolved packages, the configuration and the package models (`DESIGN.md` §8); every later change to how units are made, which no longer has to go through cabal-install's types; and a planning task per package (TASK-58), which computes one package's units from its resolution, its configuration, its model and its dependencies' units.

The component graph, the unit ids, and Backpack's includes, linking and instantiation are Lattice's already (TASK-159, TASK-160, TASK-163, TASK-164, TASK-161); this task makes the units with them. The resolved plan it starts from stays the `SolverInstallPlan` that `Latti.LockedPlan` builds from the resolution; replacing that container is TASK-168.

Depends on TASK-158: the inherited plan's types can go only when nothing past planning reads them.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `ElaboratedConfiguredPackage`, `ElaboratedInstallPlan`, `ProjectPlanning`'s elaboration and `Latti.Unit.Planned` are gone from `latti`
- [ ] #2 A package's units are made by Lattice's own code from its resolved package, the project configuration, its model and its dependencies' units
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
