---
id: TASK-36
title: Per-component Setup mode with our own driver
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:14:26Z'
labels:
  - setup
milestone: m-4
dependencies: []
type: enhancement
ordinal: 85000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Setup mode, for Custom packages, with a driver of Lattice's own (`DESIGN.md` §3, "The Setup contract"): compile `Setup.hs` against Cabal from the store; drive configure, build, copy and register with our component and unit ids, one component at a time when that Cabal is 2.0 or newer; read outputs only from `copy` and `register`. `../build-env` is a reference for computing, fetching and building a plan into a package database through `Setup`.

Undecided (`DESIGN.md` §3): per-component Setup mode on a package whose hooks reach across components, `cabal-doctest` first: whether it works unchanged, and if not, how a package that needs per-package Setup mode is recognised. Two-way: a fallback inside the planner.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `Setup.hs` is compiled against Cabal from the store
- [ ] #2 configure, build, copy and register are driven with our component and unit ids, one component at a time when that Cabal is 2.0 or newer
- [ ] #3 Outputs are read only from `copy` and `register`
- [ ] #4 A `cabal-doctest` package builds through per-component Setup mode, or `DESIGN.md` §3 says how a package that needs per-package Setup mode is recognised
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
