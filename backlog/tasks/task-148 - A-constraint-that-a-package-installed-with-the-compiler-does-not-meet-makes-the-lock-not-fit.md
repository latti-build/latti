---
id: TASK-148
title: >-
  A constraint that a package installed with the compiler does not meet makes
  the lock not fit
status: Done
assignee:
  - '@claude'
created_date: '2026-11-30T10:24:00Z'
updated_date: '2026-11-30T13:23:39Z'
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
- [x] #1 Planning from a lock names a version constraint that an installed package of the main plan does not meet, as a mismatch
- [x] #2 `latti lock` then solves around the lock, and `--locked` refuses, naming the constraint and the installed package
- [x] #3 A constraint on a package installed with the compiler that the plan does not use is no mismatch
- [x] #4 A test covers a constraint on an installed package added after locking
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
Found: planFromLock checks the constraints against the lock's entries (unmetConstraints) and nothing else; a package the plan takes installed has no entry. The solver reads a version constraint as a limit on the name, installed or from source, and `PKG source` as from source only, so an installed package of the main plan can fail to meet either.

1. Tests first, in the lock suite: a toy project planned from its lock with packages installed with the compiler, one the workspace package needs, one that one needs, one only its Setup needs, one nothing needs. A version constraint that rules out the first or the second must be a mismatch naming the constraint and the installed package; one on the Setup's or the unused one must not. See them fail on the code as it is.
2. Latti.LockedPlan: once the plan is built from the lock, take the installed packages the main plan uses (what a package of the main plan depends on, its Setup aside, and what those depend on) and report each constraint one of them does not meet: a version outside the range, or installed where the constraint asks for source. planFromLock reports these with the other mismatches, so latti lock solves around the lock and --locked refuses. A resolution the solver just made is not checked: the solver read the constraints.
3. Function-level cases for each kind of constraint. latti-projects: with-split gains containers and then `constraints: containers <0.7`: build --locked refuses naming both, latti lock adds containers from source and moves nothing else. Rehearsed by hand, not run.
4. DESIGN.md §5: the list of mismatches says a locked package's version or flags; it gains the installed package, one phrase. Whether an installed choice is a lock entry stays undecided (TASK-95). latti/README.md: the departure line goes.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Seen failing before the fix: the new cases of the `lock` suite, written first, on the code as it was: `installed: a version the plan's package does not have`, `... a package the plan's package needs does not have` and `... every one that is not met, once` each got the plan (`Right ["app-0.1 -> inst-2.0 (installed) setup-lib-1.0 (installed)"]`) where a mismatch was expected, 3 of 98 cases failed. By hand, with the latti of the parent commit, on a scratch copy of with-split that depends on containers: with `constraints: containers <0.7` added after locking, `lock --locked`, `plan --locked` and `lock` all exit 0 and the plan has `containers-0.7-40d4`.

Beyond the version constraint the criteria name, `PKG source` is checked too: the solver rules the installed package out for it, and the check of TASK-116 has the mirror case (`PKG installed` against a package locked from source). An installed package has no flags, so a flag constraint is not compared. The installed packages checked are those the main plan uses: what a package of the main plan depends on, its Setup aside, and what those depend on among the installed. In the fixture the last matters: `hashable` uses the installed `text`, which is built on the installed `binary` and `containers`.

`DESIGN.md` §5 changes in one sentence, the list of mismatches that planning from a lock names: it said a constraint that a locked package's version or flags do not meet, and now also one that a package the main plan takes installed does not meet. Whether an installed choice is a lock entry (TASK-95) is not touched: the lock has no entry for one, before and after. The fixture steps in `latti/test/Projects.hs` were rehearsed by hand in a scratch copy; `latti-projects` itself was not run in this workspace.

Integrated on one line with the other changes of the day and checked there: `cabal build all` and `cabal test all` pass (16 suites), `latti-projects` passes on its nine projects, and `bootstrap/check.sh` reports the committed export is the fixpoint.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Planning from a lock now checks the project's constraints against the packages the plan takes installed with the compiler, which have no lock entry. Once `planFromLock` (`Latti.LockedPlan`) has the plan, it takes the installed packages the main plan uses (`installedInMain`: what a package of the main plan depends on, its Setup aside, and what those depend on) and reports each constraint one of them does not meet (`unmetByInstalled`): a version outside the range, or being installed where the constraint asks for source. The lines join the other mismatches, so `latti lock` solves around the lock and `--locked` refuses: `the project constrains containers <0.7, and main has containers-0.7, installed with the compiler`. A constraint on an installed package that only a Setup uses, or that the plan does not use, is no mismatch, as a constraint is for the main plan. A plan the solver just made is not checked, since the solver read the constraints.

Verified. The `lock` suite has eleven new cases (102 pass): a toy Custom project planned from its lock, with installed packages its library needs, one of those needs, its Setup needs and nothing needs, and the function for each kind of constraint. Written first, three of them failed on the code as it was. By hand, on a scratch copy of with-split that depends on containers (0.7 with GHC 9.12.2, no lock entry): with `constraints: containers <0.7` added after locking, `lock --locked` and `plan --locked` exit 1 with the line above and `--locked does not allow solving around it.`; `latti lock` prints the mismatch, solves around the lock and reports `+ containers 0.6.8`, after which `lock --locked` passes and the plan has `containers-0.6.8` from source, the lock a fresh solve writes; with containers out of `build-depends` the same constraint changes nothing. `cabal build -j2 all` and `cabal test -j2 all` pass (15 suites). `bootstrap/export-diff.sh` between the bootstrapped latti of the main checkout and this one: no difference in the exports of 10 projects. `latti-projects` gains steps on with-split, rehearsed by hand and not run here; the bootstrap check was not run.

`latti/README.md` loses the line that said the lock was not checked. `DESIGN.md` §5 names the mismatch in its list, one sentence. Whether an installed choice is a lock entry (TASK-95) is as it was. No module or dependency is added.
<!-- SECTION:FINAL_SUMMARY:END -->
