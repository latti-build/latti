---
id: TASK-89
title: Planning's and target selection's errors have types, each with one renderer
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:13:39Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 157000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
An error is a value with a type of its own and one renderer, where it is reported (`DESIGN.md` §14, *Paths, text and order*). `Latti.Solve`, `Latti.LockedPlan`, `Latti.Analysis`, `Latti.Targets` and `Latti.Locking` return `Either String`, or a list of `String`s: the message is made where the error is found. A caller can tell one failure from another only by its text, a test can only compare prose, and how a failure is worded is decided in as many places as find it. `ProjectFileError`, `LockError` and `AnalysisError` are how it is done.

The package model's parser is TASK-134. Where one of these modules holds several errors in an `Either [e]`, how they accumulate is TASK-90; taken first, this task leaves that one a list of typed errors to move.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `Latti.Solve`, `Latti.LockedPlan`, `Latti.Analysis`, `Latti.Targets` and `Latti.Locking` each return an error type of their own, with one renderer; none returns a `String` or a list of `String`s as its error
- [ ] #2 The messages a user sees are unchanged, or each change is in the notes
- [ ] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
