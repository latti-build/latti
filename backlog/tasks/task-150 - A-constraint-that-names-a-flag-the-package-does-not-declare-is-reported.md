---
id: TASK-150
title: A constraint that names a flag the package does not declare is reported
status: To Do
assignee: []
created_date: '2026-11-30T10:24:00Z'
updated_date: '2026-12-02T03:59:16Z'
labels:
  - solver
  - project
  - cli
dependencies: []
type: feature
ordinal: 189400
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A typo in a flag constraint is silently ignored. With `constraints: splitmix +optimised-mersenne` in the project file of a project that depends on `splitmix`, which declares `optimised-mixer` and no `optimised-mersenne`, `latti lock` and `latti plan` succeed with no message, and the person who wrote it believes the flag is set. `DESIGN.md` §4 gives `constraints:` cabal-install's syntax and meaning and says nothing of a flag that does not exist; what cabal-install does with one has not been checked, and the inherited code carries a note that it never checked.

A package may declare a flag in some releases and not in others, so the report is about the release the plan has, and it cannot fail a resolution that is otherwise sound.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Planning warns once for each flag constraint of the project that names a flag the main plan's package of that name does not declare, naming the constraint, the flag and the package's version
- [ ] #2 The warning is a message of `--message-format json`, and it changes no exit status
- [ ] #3 `DESIGN.md` §4 says what a constraint on an undeclared flag does
- [ ] #4 A test covers a constraint on an undeclared flag
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
