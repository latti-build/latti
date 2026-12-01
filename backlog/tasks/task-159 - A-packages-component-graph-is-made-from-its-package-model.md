---
id: TASK-159
title: A package's component graph is made from its package model
status: To Do
assignee: []
created_date: '2026-12-01T09:30:44Z'
labels:
  - planning
  - project
dependencies: []
type: enhancement
ordinal: 127000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The order of a package's components, and which component depends on which, is computed by Cabal's `mkComponentsGraph` (`Distribution.Backpack.ComponentsGraph`), over the `PackageDescription` that `Latti.PackageDescription` renders from the package model: in the planner, once per package, and in Cabal's Backpack configure for the provider's `LocalBuildInfo`. The model already holds each component's dependencies, so the description is rendered here only for Cabal's code to read back what the model says.

Who benefits: the replacement of the inherited elaboration, which then has one fewer reason to render a description, and whoever reads the planner, which then has its component graph in Lattice's terms.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The component graph of a package, for the planner and for the provider, is made by Lattice's own code from the package model
- [ ] #2 `Distribution.Backpack.ComponentsGraph` is gone from `latti`
- [ ] #3 A cycle between the components of a package is reported, and a test pins the message
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
