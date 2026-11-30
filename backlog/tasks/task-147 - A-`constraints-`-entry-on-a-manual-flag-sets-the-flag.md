---
id: TASK-147
title: A `constraints:` entry on a manual flag sets the flag
status: Done
assignee:
  - '@claude'
created_date: '2026-11-30T10:23:59Z'
updated_date: '2026-11-30T13:23:40Z'
labels:
  - solver
  - project
milestone: m-6
dependencies: []
type: bug
ordinal: 189100
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §4 gives `constraints:` cabal-install's syntax and meaning, and there `PKG +FLAG` sets a flag whether it is automatic or manual: a manual flag is one the solver does not choose, and a constraint is how a project sets it. `latti` ignores the constraint.

Observed: with `constraints: splitmix +optimised-mixer` in the project file of a project that depends on `splitmix` (the flag is manual, default False), `latti lock` succeeds and `latti plan` shows `"optimised-mixer":false`, with no message, with or without a lock.

Expected: the plan builds `splitmix` with the flag on.

To reproduce: add `splitmix` to the `build-depends` of `latti/test/projects/with-split` and the constraint to its `cabal.project`, then `latti lock` and `latti plan`.

Cause: the plan gives every manual flag its default (`flagAssignment` in `Latti.LockedPlan`, "nothing in the project sets them"), for a resolution and for a lock alike, and the solver's answer keeps automatic flags only (`sourcePackages` in `Latti.Solve`). A lock records automatic flags (`DESIGN.md` §5), so the value of a manual flag has to come from the project's constraints each time a plan is made.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 With `constraints: PKG +FLAG` for a manual flag of a package of the main plan, `latti plan` shows the flag set and the package is built with it
- [x] #2 Adding or removing such a constraint changes the plan from an unchanged `latti.lock`, without solving
- [x] #3 A flag set through a constraint enters the unit id, so the package is rebuilt and not taken from an earlier build
- [x] #4 A `latti-projects` fixture sets a manual flag of a dependency through `constraints:` and checks the plan, with and without a lock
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
Found: the solver (pubgrub-cabal, FlagPackages) never sees a manual flag as a variable: it reads every guard on one at the flag's declared default (srFlags/srManual of the stored release), and the flag seeds a constraint makes for it name a variable that does not exist. The plan (Latti.LockedPlan.flagAssignment) gives every manual flag its default, for a lock and for a resolution, and Latti.Solve.namespacesOf configures a chosen package with manual flags at their defaults. So the constraint is dropped in three places, which have to agree.

The rule, the one constraints already have (Latti.Solve: by name, scope not read, the main plan): a constraint sets a manual flag of the package of that name the main plan has. That package id is one package wherever it is, configured once, so it has the flag in a Setup's or a tool's namespace too; another version of the name that only a Setup or a tool reaches is not constrained, as its version is not.

1. Latti.LockedPlan: one function gives a package's manual flags from the constraints (default where none names the flag; a flag constrained both ways is an error line). planFromResolution and planFromLock take the constraints and use it in flagAssignment for a package the resolution has in the main plan. A constraint on a manual flag is no mismatch of a lock, which has no value for it, so the plan changes from an unchanged lock without solving.
2. Latti.Solve: the release the solver reads has its manual flags' defaults replaced by the constrained values, for every release in the main solve and, in a namespace solve, for the version the main plan chose; namespacesOf configures with the same flags.
3. Tests: the lock suite gains cases for the function (set, unset, default, both ways, automatic flags untouched, undeclared flag ignored). latti-projects: with-split gains steps that set splitmix's manual flag through constraints: after locking (plan from the unchanged lock shows it, --locked accepts, nothing is solved), and without a lock. Proved by hand in a scratch copy: latti plan with and without a lock, the unit id of splitmix, and a build with the flag (the -D of the flag's cpp-options).
4. latti/README.md: the departure line goes; the undeclared flag (TASK-150) keeps its own.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Seen failing before the fix: the latti built from the parent commit, on a scratch copy of with-split that depends on splitmix, with `constraints: splitmix +optimised-mixer` added after locking: `latti lock --locked` succeeds and `latti plan --locked` has `"optimised-mixer":false`. The new cases of the `lock` suite fail with either half of the fix taken out: with the plan's reading of the constraints off, `manual flag: set by a constraint: the plan` has `dep-1.0 -fast` (4 of 91 cases fail); with the solver's off, the resolution lacks `extra-1.0` and the plan is `dep-1.0 needs extra, which is neither in the resolution nor installed with the compiler`; with a namespace's solve reading the main plan's package unconstrained, `dep-1.0 gets other dependencies in tools: tool:tool than elsewhere in the plan`.

Criterion 4 is left unchecked: the steps are in `latti/test/Projects.hs` (with-split), `latti-projects` compiles, and each step's command and expected texts were run by hand in a scratch copy brought to the state the fixture is in at that point, but the suite itself was not run in this workspace.

A choice the task did not spell out: which package a constraint on a manual flag reaches. It follows the rule constraints already have (by name, scope not read, the main plan): the package of that name the main plan has. That package id is one package wherever it is, so a Setup's or a tool's namespace that takes it has it with the flag; another version of the name that only a Setup or a tool reaches keeps its defaults. A flag constrained both ways is an error line naming the package and the flag, from the plan and from the solver.

Integrated on one line with the other changes of the day and checked there: `cabal build all` and `cabal test all` pass (16 suites), `latti-projects` passes on its nine projects, and `bootstrap/check.sh` reports the committed export is the fixpoint. The steps added to `with-split` in `latti-projects` ran there and passed.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
A `constraints:` entry on a manual flag now sets the flag, with a lock and without. Three places dropped it and now read it through one function, `Latti.LockedPlan.manualFlags` (each manual flag the package declares, at the constrained value or its default): the plan, for a lock and for a resolution alike (`planFromResolution` takes the project's constraints); the release the solver reads, whose manual flags pubgrub-cabal takes at their declared defaults, so the constrained value is put there (`Latti.Solve.withManualFlags`); and the configuration `Latti.Solve` reads a chosen package's Setup and tool namespaces from. The solver therefore resolves what the package needs with the flag as constrained, and the plan finds it. A lock records no manual flag and a constraint on one is no mismatch, so adding or removing the constraint changes the plan from an unchanged lock without solving, unless the flag brings a dependency the lock lacks, which is a mismatch like any other.

A constraint is for the main plan: it sets the flag of the package of that name the main plan has, in whatever namespace that package id also is, and not of another version that only a Setup or a tool reaches. A flag constrained both ways is an error.

Verified. By hand, on a scratch copy of with-split with splitmix (manual flag `optimised-mixer`, default off): the plan from the unchanged lock goes from `"optimised-mixer":false`, unit `splitmix-0.1.3.2-045e322a8b4941e3`, to `true`, unit `splitmix-0.1.3.2-59bcf190eea417b0`, with `-optP-DOPTIMISED_MIX32=1` in its compile commands, `latti lock` and `lock --locked` leave the lock byte for byte and print nothing of solving, and removing the constraint gives the first plan back; with no lock the plan is the same and the lock written is the same file; `latti build --locked` builds splitmix again under the new unit id and is then up to date. The `lock` suite has ten new cases on a toy index (91 pass): the solver's resolution and the plan of it, at the default, set, set to the default, on a package only the tools' namespace has, on an undeclared flag, both ways; and the plan from a lock with and without the constraint, and from a lock that lacks what the flag needs. `cabal build -j2 all` and `cabal test -j2 all` pass (15 suites). `bootstrap/export-diff.sh` between the bootstrapped latti of the main checkout and this one: no difference in the exports of 10 projects. `latti-projects` and the bootstrap check were not run here.

`latti/README.md` loses the line that said the constraint was not applied; the undeclared flag (TASK-150) keeps its own. `DESIGN.md` is unchanged: §4 already gives `constraints:` cabal-install's meaning. No module or dependency is added.
<!-- SECTION:FINAL_SUMMARY:END -->
