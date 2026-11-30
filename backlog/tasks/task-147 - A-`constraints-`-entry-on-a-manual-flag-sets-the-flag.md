---
id: TASK-147
title: A `constraints:` entry on a manual flag sets the flag
status: To Do
assignee: []
created_date: '2026-11-30T10:23:59Z'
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
- [ ] #1 With `constraints: PKG +FLAG` for a manual flag of a package of the main plan, `latti plan` shows the flag set and the package is built with it
- [ ] #2 Adding or removing such a constraint changes the plan from an unchanged `latti.lock`, without solving
- [ ] #3 A flag set through a constraint enters the unit id, so the package is rebuilt and not taken from an earlier build
- [ ] #4 A `latti-projects` fixture sets a manual flag of a dependency through `constraints:` and checks the plan, with and without a lock
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
