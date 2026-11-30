---
id: TASK-148
title: >-
  A constraint that a package installed with the compiler does not meet makes
  the lock not fit
status: To Do
assignee: []
created_date: '2026-11-30T10:24:00Z'
labels:
  - solver
  - project
milestone: m-6
dependencies: []
type: bug
ordinal: 189200
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A constraint added to the project file after locking is ignored when the package it names is one the plan takes installed with the compiler. `DESIGN.md` §5 has a lock that does not fit solved around, and the check of a lock against the project's constraints (`unmetConstraints` in `Latti.LockedPlan`) sees the packages the lock has: an installed choice has no lock entry, so nothing is compared.

Observed: `latti/test/projects/with-split` with `containers` added to its `build-depends`, on GHC 9.12.2, locks with no entry for `containers` and plans the installed `containers-0.7`. With `constraints: containers <0.7` then added, `latti lock --locked` succeeds and `latti plan --locked` still has `containers-0.7`, with no message.

Expected: the lock does not fit. Without a lock the same project resolves to `containers-0.6.8` from source, so `latti lock` should solve around the lock and add that entry, and `--locked` should refuse, naming the constraint and the installed package.

Whether an installed choice is a lock entry is undecided (TASK-95). This does not wait for it: the plan built from the lock names the installed packages it uses, and those of the main plan can be checked against the constraints as the locked ones are.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Planning from a lock names a version constraint that an installed package of the main plan does not meet, as a mismatch
- [ ] #2 `latti lock` then solves around the lock, and `--locked` refuses, naming the constraint and the installed package
- [ ] #3 A constraint on a package installed with the compiler that the plan does not use is no mismatch
- [ ] #4 A test covers a constraint on an installed package added after locking
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
