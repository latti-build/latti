---
id: TASK-116
title: 'A lock that does not meet the project''s constraints: is taken as fitting'
status: To Do
assignee: []
created_date: '2026-11-24T09:08:17Z'
labels:
  - solver
  - project
dependencies: []
type: bug
ordinal: 188000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §5 counts a constraint of the project that a locked package does not meet among the ways a lock does not fit: `latti lock` then solves around it, and `--locked` refuses. `latti` does not check the lock against `constraints:`. With `constraints: split < 0.2.5` added to a project whose lock pins `split-0.2.5.1`, `latti lock` keeps the pin and `latti build --locked --dry-run` plans `split-0.2.5.1`, both with no message: a constraint added after locking is silently ignored. A dependency's own bounds are checked ("needs prettyprinter >=1.7 && <1.8, and main has prettyprinter-1.6.2"); the project's constraints are not.

It is also what the warning for a deprecated version in a lock (TASK-115) can name as a way to move one package, before `latti upgrade` exists (TASK-106).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Planning from a lock names a version constraint or a flag constraint of the project that a locked package does not meet, as a mismatch
- [ ] #2 `latti lock` then solves around the lock, moving the packages the constraint rules out and no others
- [ ] #3 `--locked` refuses such a lock, naming the constraint and the locked package
- [ ] #4 A test covers a version constraint and a flag constraint added after locking
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
