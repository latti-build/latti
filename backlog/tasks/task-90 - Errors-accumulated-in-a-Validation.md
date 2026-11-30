---
id: TASK-90
title: Errors accumulated in a Validation
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:13:39Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 158000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Errors that do not depend on each other accumulate in a `Validation (NonEmpty e)` (`Latti.Package.Validation`, the vendored copy of `validation-micro`), never an `Either [e]`: a failure then always carries an error, which `Either [e]` does not say (`DESIGN.md` §14, *Paths, text and order*). There is one `Validation`, `latti-package`'s, and it has no conversion to or from `Either`, so `latti` turns the model's result back into an `Either` by hand to keep it.

The places: `Latti.Lock`'s `Check`, an applicative of its own over `Either [LockError]`, and `parseLock`; `parseProjectFile`; `Latti.Targets`' `traverseCollect` and the selections; `Latti.LockedPlan`'s `collect` and its `Either [LockProblem]`; `Latti.Analysis.Graph.runAnalysis`; and `Latti.Workspace` and `workspacePackage`, which turn the model's `Validation` back into an `Either`.

A list that is one error, such as a cycle, is not an accumulation (TASK-135). Where a module's errors are still `String`s, giving them a type is TASK-89.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `Latti.Package.Validation` has conversions to and from `Either`
- [ ] #2 `Latti.Lock`, `parseProjectFile`, `Latti.Targets`, `Latti.LockedPlan`, `runAnalysis`, `Latti.Workspace` and `workspacePackage` accumulate in a `Validation (NonEmpty e)`; no `Either [e]` is left in them
- [ ] #3 `Latti.Lock`'s `Check` applicative is gone
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
