---
id: TASK-168
title: Units are made from the resolution without cabal-install's solver plan
status: To Do
assignee: []
created_date: '2026-12-01T22:40:16Z'
labels:
  - planning
  - project
dependencies: []
priority: medium
type: enhancement
ordinal: 127000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The resolution (`Latti.LockedPlan`, from the lock or from what `Latti.Solve` decided) is turned into the configured units in two steps. `planFromResolution` works out each package's flags, stanzas and edges per component, in their namespaces, and puts them in cabal-install's `SolverInstallPlan` of `SolverPackage`s and `InstSolverPackage`s, checked by cabal-install's `validateSolverResult`; the construction of the units (TASK-162) then reads that plan through `InstallPlan.fromSolverInstallPlan`. The container is there only because the inherited elaboration read it: the edges in it are Lattice's, and the solver it is named after is not cabal-install's (`Latti.Solve`).

Who benefits: whoever works on planning, who then has one representation of the resolved packages, Lattice's own, between the resolution and the units (`DESIGN.md` §5, §8); and a planning task per package (TASK-58), whose input is then a value of Lattice's own types.

It is taken after TASK-162, whose code it changes the input of; on the inherited elaboration it would change code that TASK-162 deletes.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `planFromResolution` gives Lattice's own resolved packages: each one's source, flags, stanzas and edges per component, and the namespaces each is reached in
- [ ] #2 `SolverInstallPlan`, `SolverPackage`, `InstSolverPackage` and `InstallPlan.fromSolverInstallPlan` are gone from `latti`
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
