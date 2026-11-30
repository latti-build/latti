---
id: TASK-124
title: A resolution conflict's proof is pinned by a `latti-projects` fixture
status: To Do
assignee: []
created_date: '2026-11-30T09:05:03Z'
updated_date: '2026-11-30T09:19:09Z'
labels:
  - solver
  - repo-ci
milestone: m-6
dependencies: []
type: chore
ordinal: 77000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
When a project's bounds cannot be met, `latti` prints PubGrub's derivation: the headline and the proof that `pubgrub-cabal` renders (`reportHeadline` and `reportConflict`, where a solve returns `NoSolution` in `latti/src/Latti/Solve.hs`). That text is all a user has to fix the project with (`DESIGN.md` §5, "The solver"), and nothing checks it. No suite under `latti/test` has a project that cannot be resolved, so a release of `pubgrub-cabal`, a change to how `latti` seeds a solve, or a change to which namespace reports, can turn the proof into noise, or the failure into a crash, and nobody is told.

`latti-projects` has the means: its `Fails` step runs `latti` and requires texts in its output (`latti/test/Projects.hs`). Its failing fixtures are a lock that does not fit (`with-split`) and a plan refused after solving (`custom-no-setup`); neither is a conflict.

The conflict has to hold at every index state, so that the fixture does not start resolving as Hackage grows: two bounds that exclude each other among releases that exist, not a bound that no release meets yet.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti-projects` has a project whose dependencies cannot be resolved: `latti lock` on it exits non-zero, writes no `latti.lock` and builds nothing
- [ ] #2 Its standard error holds the proof: the lines naming both packages and the ranges that exclude each other, as the fixture lists them
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
