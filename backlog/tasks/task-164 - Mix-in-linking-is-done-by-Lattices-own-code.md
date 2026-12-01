---
id: TASK-164
title: Mix-in linking is done by Lattice's own code
status: To Do
assignee: []
created_date: '2026-12-01T13:55:44Z'
updated_date: '2026-12-01T13:55:54Z'
labels:
  - planning
  - project
dependencies: []
priority: medium
type: enhancement
ordinal: 192500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Mix-in linking (DESIGN.md §8) unifies each component's requirements with what its includes provide and gives it its module shape. It runs Cabal's Backpack code, carried as source: `Distribution.Backpack.LinkedComponent`, `MixLink` and `UnifyM`, about 1,300 lines, whose unification monad (mutable references in `ST`, error reporting through `LogProgress`) is shaped for Cabal's configure. It runs once in the planner, per component, and once more in Backpack's configure for the provider's `LocalBuildInfo`, both from the includes `Latti.ComponentIncludes` resolves.

Who benefits: anyone with a Backpack package, whose units' linking is then Lattice's code that can be read and changed, with errors reported as values; and the replacement of the inherited elaboration (TASK-162), which then links components without Cabal's Backpack code.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Mix-in linking, in the planner and for the provider, is computed by Lattice's own code from the components' includes
- [ ] #2 `Distribution.Backpack.LinkedComponent`, `MixLink` and `UnifyM` are gone from `latti`
- [ ] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [ ] #4 An error of mix-in linking is reported, with a test pinning the message
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
