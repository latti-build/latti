---
id: TASK-90
title: Errors accumulated in a Validation
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:59Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 158000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Errors that do not depend on each other accumulate in a `Validation (NonEmpty e)` (`Latti.Package.Validation`, the vendored copy of `validation-micro`), never an `Either [e]` (`DESIGN.md` §14). `Validation` gains conversions to and from `Either`.

The places: `Latti.Lock`'s `Check`, an applicative of its own, and `parseLock`; `parseProjectFile`; `Latti.Targets`' `traverseCollect` and the selections; `Latti.LockedPlan`'s `collect` and its `Either [LockProblem]`; `runAnalysis`; and `Latti.Workspace` and `workspacePackage`, which turn the model's `Validation` back into an `Either` to keep it.

Not `Latti.Engine.Rules`' cycle, a list that is one error, which gets a type.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `Latti.Package.Validation` has conversions to and from `Either`
- [ ] #2 `Latti.Lock`, `parseProjectFile`, `Latti.Targets`, `Latti.LockedPlan`, `runAnalysis`, `Latti.Workspace` and `workspacePackage` accumulate in a `Validation (NonEmpty e)`; no `Either [e]` is left in them
- [ ] #3 `Latti.Engine.Rules`' cycle is one error with a type
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
