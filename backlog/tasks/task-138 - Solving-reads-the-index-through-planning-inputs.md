---
id: TASK-138
title: Solving reads the index through planning inputs
status: To Do
assignee: []
created_date: '2026-11-30T09:05:08Z'
updated_date: '2026-11-30T09:19:14Z'
labels:
  - planning
  - solver
dependencies:
  - TASK-57
priority: medium
type: enhancement
ordinal: 125500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
With no lock, or with a lock that does not fit, resolution solves, and for that planning reads every package of the index at the index state through the inherited `IndexUtils` (`getSourcePackagesAtIndexState`, from `ProjectPlanning`'s `getSourcePackages`), in IO, where no planning task sees what was read. So the solving case of resolution stays outside the engine after the locked case is a task (TASK-57): `latti lock` and a build without a lock plan it from nothing each time, and the oracle of `DESIGN.md` §8 cannot cover it.

The solver reads a release from the derived index where it has one (`Latti.DerivedIndex`; `Latti.Solve`), by the index's tar blocks; what goes round the engine is the reading of the index cache and of the source packages made from it. This is about how solving reads the index it has, not how the index is fetched and verified: whether `haskell-tuf` can verify the index Hackage serves is a question of its own (TASK-37), and the inherited code that downloads and verifies the index stays as it is here.

Depends on TASK-57: resolution is a planning task, with the lock and the registers as inputs, and this is its other case.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Solving, with no lock or with one that does not fit, is the planning task that reads a lock that fits, and the index entries it reads are inputs of planning
- [ ] #2 Planning does not call `IndexUtils.getSourcePackagesAtIndexState`
- [ ] #3 The oracle in `latti-projects` covers a lock that does not fit: the plan brought up to date equals the plan made with no traces
- [ ] #4 The lock that `latti lock` writes for this repository and for every fixture is byte-identical
- [ ] #5 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
