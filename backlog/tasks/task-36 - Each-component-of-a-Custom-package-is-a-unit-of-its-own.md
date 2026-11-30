---
id: TASK-36
title: Each component of a Custom package is a unit of its own
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:15:06Z'
labels:
  - setup
dependencies: []
type: feature
ordinal: 85000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §3 ("Custom: Setup mode under the Setup contract") makes each component of a Custom package a unit of its own, configured, built, copied and registered by its own Setup invocations, when the Cabal in its setup closure is 2.0 or newer, the first with component targets and `--cid`; with an older Cabal the whole package is one unit. The actions stay opaque, but store keys (§9), providers (§8) and target patterns (§13) then see components, as they do for every other build type, and a Custom package's test suite is an action of its own. haskell.nix has built Custom packages per component for years.

`latti` builds a Custom package as one per-package unit, as cabal-install does (`latti/README.md`, "Where it departs"; the planner's `ElabPackage` nodes, read in `latti/src/Latti/Unit/Planned.hs`). So building one executable of a Custom package builds all of its components, a change to one component runs the whole Setup build again, and a dependent of its library waits for its executables and test suites.

What is already Lattice's own: the Setup executable is compiled by an action of the graph, against the `Cabal` of its setup closure (the "ghc setup" edge in `latti/src/Latti/Export.hs`), its phases are edges, and its record is the one `register --inplace --gen-pkg-config` writes. One reading does not follow the Setup contract: an executable that a Setup-mode unit installs is read undeclared, since no action of the unit says it writes it (`latti/README.md`, "Where it departs").

One question is undecided, and §3 names this task for it: whether hooks that reach across components at configure time work unchanged. `cabal-doctest` is the case, its hook writing a module for the test suite from the library's configuration. It is answered by building one. The fallback, per-package Setup mode for such a package, is two-way: a decision inside the planner.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 For a Custom package whose setup closure has Cabal 2.0 or newer, `latti plan` has one unit per component; with an older Cabal, one unit for the package
- [ ] #2 `latti build PKG:exe:NAME` of such a package runs no action of its other executables or of its test suites
- [ ] #3 `latti test PKG:test:NAME` of such a package builds and runs that test suite alone
- [ ] #4 What a dependent reads of a Setup-mode unit is what `copy` and `register` wrote into the directories latti passed, each file declared as an output of an action
- [ ] #5 A package that uses `cabal-doctest` builds and its doctest suite runs with a unit per component, or `DESIGN.md` §3 says how a package that needs per-package Setup mode is recognised; either way §3 no longer says the question is undecided
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
