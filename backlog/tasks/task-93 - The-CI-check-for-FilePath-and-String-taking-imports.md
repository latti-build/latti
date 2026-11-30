---
id: TASK-93
title: The CI check for FilePath and String-taking imports
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:13:40Z'
labels:
  - text-order
  - repo-ci
dependencies: []
type: chore
ordinal: 161000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Nothing stops new code from holding a `FilePath` (`DESIGN.md` §14, *Paths, text and order*). CI refuses `FilePath`, and an import of `System.FilePath`, `System.Directory` or `System.Process`, outside a listed set of modules in `Latti.*`, `latti-engine` and `latti-hackage`. Their `OsPath` counterparts (`System.OsPath`, `System.Directory.OsPath`) are what new code uses, and `latti-engine` imports them: the check must not take one for the other.

The list starts as the modules that have them: 42 of the 56 `Latti.*` modules name `FilePath`, `latti-hackage`'s store does, and no module of `latti-engine`'s library does. It shrinks as the path tasks (TASK-48, TASK-130, TASK-131, TASK-132) and the other `text-order` tasks land, each taking its modules off it; what is left at the end is the modules that call a library taking a `String`. The inherited `Distribution.*` modules are outside the check, and have their own count (TASK-50).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 CI refuses `FilePath`, and an import of `System.FilePath`, `System.Directory` or `System.Process`, outside a listed set of modules in `Latti.*`, `latti-engine` and `latti-hackage`; an import of `System.OsPath` or `System.Directory.OsPath` is not refused
- [ ] #2 The list is the modules that have them today, and the check says how to shrink it
- [ ] #3 A module on the list that no longer has any of them fails the check until it is taken off, so the list cannot go stale
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
