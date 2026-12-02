---
id: TASK-149
title: >-
  A bound on a version with a trailing zero has one answer in the solver and in
  the plan
status: To Do
assignee: []
created_date: '2026-11-30T10:24:00Z'
updated_date: '2026-12-02T03:59:14Z'
labels:
  - solver
dependencies: []
type: bug
ordinal: 189300
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The solver and the plan disagree about whether a version is in a range when the two differ by trailing zeros, and the user gets an error that reads like a bug in `latti`.

Observed: with `build-depends: base, split ==0.2.5.0` in `latti/test/projects/with-split` (Hackage has `split-0.2.5` and no `split-0.2.5.0`), `latti lock` prints `error: the solver's resolution does not give a plan:` and `with-split:lib needs split ==0.2.5.0, and main has split-0.2.5`.

Expected: one answer. To `Cabal-syntax`, whose reading of a `.cabal` file Lattice follows, `0.2.5` and `0.2.5.0` are different versions, so the bound admits no release and resolution should fail with the solver's proof, naming the bound.

Cause: `Latti.Solve` hands the solver versions in which trailing zeros are insignificant (`V.fromCabalVersion`; "where two releases are one solver version (1.2 and 1.2.0), the newer is kept"), while `Latti.LockedPlan` compares with `Cabal-syntax`'s `withinRange`. The same difference reaches the check of a lock against a dependency's bounds and against the project's constraints: a lock the solver thinks fits can be refused by the plan, and solving around it gives the same lock back. The version type is `pubgrub-cabal`'s, which `latti` takes from Hackage, so the fix may need a release of it from the sibling repository `../pubgrub-hs`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti lock` on a package with `build-depends: split ==0.2.5.0` fails in resolution, with a proof that names the bound, and never with `the solver's resolution does not give a plan`
- [ ] #2 The solver, the plan built from a resolution or a lock, and the check of a lock against constraints use one comparison of versions, `Cabal-syntax`'s
- [ ] #3 Two releases of a package whose versions differ only by trailing zeros are two candidates of the solver
- [ ] #4 A test covers a bound that names a version with a trailing zero
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
