---
id: TASK-89
title: Errors with a type
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:59Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 157000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
An error has a type of its own (`DESIGN.md` §14). `Latti.Solve`, `Latti.LockedPlan`, `Latti.Analysis`, `Latti.Targets`, `Latti.Locking` and the package model's parser return `Either String`. Each gets an error type and one renderer, as `ProjectFileError`, `LockError` and `AnalysisError` have.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `Latti.Solve`, `Latti.LockedPlan`, `Latti.Analysis`, `Latti.Targets`, `Latti.Locking` and the package model's parser each return an error type of their own, with one renderer
- [ ] #2 The messages a user sees are unchanged, or the change is in the notes
- [ ] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
