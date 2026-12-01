---
id: TASK-161
title: Backpack packages are linked and instantiated by Lattice's own code
status: To Do
assignee:
  - '@claude'
created_date: '2026-12-01T09:30:45Z'
updated_date: '2026-12-01T13:55:55Z'
labels:
  - planning
  - project
dependencies:
  - TASK-164
type: enhancement
ordinal: 127200
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Instantiation for a Backpack package, and the provider's per-component build information, run Cabal's Backpack code, carried as source: `Distribution.Backpack.ReadyComponent` and `Distribution.Backpack.Configure`, which runs mix-in linking once more and builds the `ComponentLocalBuildInfo`s of a unit for the provider's `LocalBuildInfo`. The provider cannot stop linking again while a whole-package unit (a Custom or Hooks package) carries no per-component linking of its own: Backpack's configure derives those components' ids from the unit's.

It is the last of Cabal's Backpack linking code in `latti`: a component's includes are Lattice's own (TASK-163), and mix-in linking becomes Lattice's own (TASK-164).

Who benefits: anyone with a Backpack package, whose units' instantiation is then Lattice's code; and the replacement of the inherited elaboration (TASK-162), which then needs nothing of Cabal's Backpack modules but the types the providers keep.

Depends on TASK-164: instantiation and the provider's build information start from Lattice's own linked components.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [ ] #2 Instantiation, in the planner, and the provider's per-component build information are computed by Lattice's own code
- [ ] #3 `Distribution.Backpack.ReadyComponent` and `Distribution.Backpack.Configure` are gone from `latti`, and with them the last of Cabal's linking modules
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
