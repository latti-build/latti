---
id: TASK-153
title: The planning database holds no key of a package that has left the project
status: To Do
assignee: []
created_date: '2026-11-30T13:39:05Z'
updated_date: '2026-12-01T14:32:13Z'
labels:
  - planning
  - engine
milestone: m-7
dependencies: []
type: enhancement
ordinal: 123500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti` keeps planning's traces and values between runs in `.latti/cache/planning`. A session starts from what the one before kept and writes back everything it started from, with what it computed in place (`sessionDatabase` in `Latti.Engine.Task`), so a key that nothing asks for any more stays for good: the file grows with every package, file and directory the project ever named, and each kept value is carried along.

Observed: a project of two packages `a` and `b`; after `packages:` loses `b` and its directory is deleted, two more runs of `latti build --dry-run` leave `package-file b/b.cabal` in `.latti/cache/planning` (2 occurrences, where there were 3).

Expected: what a project no longer names is gone from its database once `latti` has planned without it.

It is small today, when only the workspace stage is kept, and it grows with every stage that becomes planning tasks: a unit's analysis is a key per unit, and a unit id changes with its configuration. The format of the database is undecided (TASK-16), and a format that is appended to would need the same rule.

A run that reaches only part of planning must not cost the rest its traces: which keys a run may drop is the question the worker settles, and the criteria below are what any answer has to meet.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 After a workspace package leaves `packages:` and `latti` plans again, `.latti/cache/planning` names none of that package's keys
- [ ] #2 A run that reaches only part of planning leaves the traces of the rest standing: the run after it computes no task it would not have computed otherwise
- [ ] #3 `latti-engine`'s `task` suite covers a key that a later session no longer reaches
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
