---
id: TASK-116
title: A lock that does not meet the project's constraints does not fit
status: Done
assignee: []
created_date: '2026-11-24T09:08:17Z'
updated_date: '2026-11-30T10:09:39Z'
labels:
  - solver
  - project
milestone: m-6
dependencies: []
type: bug
ordinal: 188000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §5 counts a constraint of the project that a locked package does not meet among the ways a lock does not fit: `latti lock` then solves around it, and `--locked` refuses. `latti` does not check the lock against `constraints:`. Observed: with `constraints: split < 0.2.5` added to a project whose lock pins `split-0.2.5.1` in the main plan, `latti lock` keeps the pin and `latti build --locked --dry-run` plans `split-0.2.5.1`, both with no message. Expected: the first moves `split`, the second fails naming the constraint. Any project and any package its lock pins reproduce it. A constraint added after locking is silently ignored, which is the worst outcome for someone adding one to keep a broken release out.

A dependency's own bounds are checked ("needs prettyprinter >=1.7 && <1.8, and main has prettyprinter-1.6.2"); the project's constraints are not: `planFromLock` (`Latti.LockedPlan`) is not given them, and its caller in `Distribution.Client.ProjectPlanning` passes none, while the solver reads them as `wConstraints` (`Latti.Solve`).

It is also what the warning for a deprecated version in a lock (TASK-115) can name as a way to move one package, before `latti upgrade` exists (TASK-126).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Planning from a lock names a version constraint or a flag constraint of the project that a locked package does not meet, as a mismatch
- [x] #2 `latti lock` then solves around the lock, moving the packages the constraint rules out and no others
- [x] #3 `--locked` refuses such a lock, naming the constraint and the locked package
- [x] #4 A test covers a version constraint and a flag constraint added after locking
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
1. `Latti.LockedPlan`: a pure function gives, one line each, the project's constraints that the lock's main plan does not meet (a version range, an automatic flag, installed-only), read as the solver reads them (`Latti.Solve.constraintSeeds`: by name, scope not read, main plan only). `planFromLock` takes the constraints and reports those lines as misfits, with the others.
2. `Distribution.Client.ProjectPlanning`: `fromLock` passes `depResolverConstraints`, the list the solver is given.
3. Tests: the `lock` suite pins the lines for a version and a flag constraint; `latti-projects` adds both after locking on `with-split`, checks that `--locked` refuses and that `latti lock` moves that package and no other.
4. `latti/README.md`: the departure line goes.
<!-- SECTION:PLAN:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Planning from a lock now checks the project's constraints. `Latti.LockedPlan.unmetConstraints` gives one line for each constraint the lock's main plan does not meet, reading a constraint as the solver does (`Latti.Solve`: by name, scope not read, main plan only): a locked version outside the range, an automatic flag locked the other way, a package locked from source that the constraint wants installed. `planFromLock` takes the constraints the solver is given (`depResolverConstraints`, so a `hackage:NAME@VERSION` entry of `packages:` too) and reports those lines as misfits with the others, so `latti lock` solves around the lock and `--locked` refuses.

A lock records packages built from source and their automatic flags, so that is all the check sees. Not checked: a constraint that a package installed with the compiler does not meet (it has no lock entry; whether an installed choice is one is TASK-95).

Found on the way, and not fixed here: a `constraints:` entry on a manual flag is not applied at all, with or without a lock. `constraints: splitmix +optimised-mixer` plans `optimised-mixer` at its default, False, with no message, and so does a flag the package does not declare. `latti/README.md` ("Is it the design?") now says so; it has no task.

Verified: the `lock` suite pins the line for each kind of constraint and each reason one is not checked (81 cases pass). `latti-projects` adds `constraints: split <0.2.4` and then `async +bench` to `with-split` after locking: `build --locked` fails naming the constraint and the locked package, `latti lock` moves that package and no other, and the lock then plans without solving. With the latti built before the change, the same constraint is accepted and `split-0.2.5.1` stays. `cabal build all` and `cabal test all` pass, `latti-projects` passes on its nine projects, and `bootstrap/check.sh` reports the committed export is the fixpoint.
<!-- SECTION:FINAL_SUMMARY:END -->
