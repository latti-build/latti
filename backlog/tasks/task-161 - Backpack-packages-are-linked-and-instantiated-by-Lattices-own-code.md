---
id: TASK-161
title: Backpack packages are linked and instantiated by Lattice's own code
status: Done
assignee:
  - '@claude'
created_date: '2026-12-01T09:30:45Z'
updated_date: '2026-12-01T16:25:36Z'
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
- [x] #1 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [x] #2 Instantiation, in the planner, and the provider's per-component build information are computed by Lattice's own code
- [x] #3 `Distribution.Backpack.ReadyComponent` and `Distribution.Backpack.Configure` are gone from `latti`, and with them the last of Cabal's linking modules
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
1. Latti.Instantiation: substitution of an instantiation into an open unit and module (total: an unfilled requirement is a value), and the instances a set of closed units reaches, as a map by unit id; Latti.Analysis.Autogen takes its substitution from it.
2. The planner's instantiateInstallPlan builds its nodes from those instances (a component's linked library dependencies), and an indefinite unit's hole-free includes made definite, as before; ordering by unit id kept.
3. Latti.ComponentBuildInfo replaces Distribution.Backpack.Configure and ReadyComponent for the provider: each component's id (the unit's, or derived from a whole-package unit's), includes, linking, instances (a component's provisions, includes and tools), the closure check, the installed index of what the components reach, and the ComponentLocalBuildInfos in the same order Cabal's gave.
4. Delete Distribution.Backpack.Configure, ReadyComponent and PreExistingComponent.
5. Temporary differential against Cabal's Configure over the test projects' units (not committed); export-diff, latti-projects, bootstrap check, cabal test all; README.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Evidence: a temporary guard in Latti.Provider ran Cabal's configureComponentLocalBuildInfos beside componentBuildInfos on every unit and stopped on any difference in the ComponentLocalBuildInfos or the installed index. It never fired over export-diff (10 projects), latti-projects (9) and a scratch Backpack project of 14 units (nested instances, a signature library filled by two implementations, renaming mixins with requires, re-exports, a build tool of an indefinite library, a test suite), whose Ninja and JSON exports were byte-identical between the old and new binaries. The guard was then removed with the three modules.
Final checks on the committed tree: cabal build all without warnings; cabal test all, 21 suites PASS (new: instantiation, 6 cases); export-diff 'no difference in the exports of 10 projects'; latti-projects all 9 ok; bootstrap/export.sh rewrote the module lists in build.ninja and the registration record; check.sh: the fixpoint holds.
The README's count of modules under Cabal's names was stale before this task (83 modules, 20,100 lines, where the tree had 78 at TASK-163); it now gives the measured 68 modules, about 15,400 lines.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Instantiation and the provider's per-component build information are Lattice's own code. Latti.Instantiation holds substitution and the closure of instances a set of units reaches; the planner's instantiateInstallPlan and Latti.Analysis.Autogen use it. Latti.ComponentBuildInfo makes a unit's ComponentLocalBuildInfos and installed index from the unit and its dependencies' records (component ids, includes, linking, instances, closure check), in Cabal's order. Distribution.Backpack.Configure, ReadyComponent and PreExistingComponent are deleted; what remains under Distribution.Backpack is ids and module shapes. Departures, in latti/README.md: the package of a requirement's filler is read off its record anywhere in the closure (Cabal gave nonexistent-package-this-is-a-cabal-bug outside the direct dependencies); the component graphs are no longer written to the debug log; a missing dependency is reported without Cabal's advice about indefinite packages installed elsewhere. Verified equal to Cabal's code on every unit of the exports, latti-projects and a 14-unit Backpack project; exports byte-identical; bootstrap fixpoint holds. The provider still links a second time, which goes only when a whole-package unit carries per-component linking (TASK-162).
<!-- SECTION:FINAL_SUMMARY:END -->
