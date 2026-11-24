---
id: TASK-93
title: The CI check for FilePath and String-taking imports
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:15:01Z'
labels:
  - text-order
  - repo-ci
dependencies: []
type: chore
ordinal: 161000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Nothing stops new code from holding a `FilePath` (`DESIGN.md` §14). CI refuses `FilePath`, and an import of `System.FilePath`, `System.Directory` or `System.Process`, outside a listed set of modules in `Latti.*`, `latti-engine` and `latti-hackage`.

The list starts as the modules that have them and shrinks as the other `text-order` tasks and the path tasks (TASK-48, TASK-50) land; what is left at the end is the modules that call a library taking a `String`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 CI refuses `FilePath`, and an import of `System.FilePath`, `System.Directory` or `System.Process`, outside a listed set of modules in `Latti.*`, `latti-engine` and `latti-hackage`
- [ ] #2 The list is the modules that have them today, and the check says how to shrink it
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
