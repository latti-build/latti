---
id: TASK-161
title: Backpack packages are linked and instantiated by Lattice's own code
status: To Do
assignee: []
created_date: '2026-12-01T09:30:45Z'
labels:
  - planning
  - project
dependencies: []
type: enhancement
ordinal: 127200
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Mix-in linking and instantiation for a Backpack package run Cabal's Backpack code, carried as source in `latti/src/Distribution/Backpack` (`ConfiguredComponent`, `LinkedComponent`, `MixLink`, `UnifyM`, `ReadyComponent`, about 2,600 lines with their helpers): once in the planner, per component, and once in Cabal's Backpack configure for the provider's `LocalBuildInfo`. It is the largest piece of the inherited elaboration, it reads the rendered `PackageDescription`, and its unification monad is shaped for Cabal's configure, not for planning.

Who benefits: anyone with a Backpack package, whose units' linking is then Lattice's code that can be read and changed; and the replacement of the inherited elaboration, which then needs nothing of Cabal's Backpack modules but the types the providers keep.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Mix-in linking and instantiation, in the planner and for the provider, are Lattice's own code
- [ ] #2 Cabal's linking modules (`ConfiguredComponent`, `LinkedComponent`, `MixLink`, `UnifyM`, `ReadyComponent`) are gone from `latti`
- [ ] #3 The `backpack` fixture of `latti-projects` builds and its suites pass, and a signature no package fills is reported, with a test pinning the message
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
