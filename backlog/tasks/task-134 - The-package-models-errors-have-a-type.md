---
id: TASK-134
title: The package model's errors have a type
status: To Do
assignee: []
created_date: '2026-11-30T09:05:07Z'
updated_date: '2026-11-30T09:13:41Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 157500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-package`'s parser gives `Validation (NonEmpty String)` (`Latti.Package.Parse.Parsed`), for a `.cabal` file and for a `.buildinfo`: every error is a message made where it is found. `latti` reports them for a workspace package, and makes a release of the index that the model refuses a release with no component (`Latti.Package.Read`). It can tell a file of a newer `cabal-version` from a malformed one, or say which field an error is about, only by reading the text. An error is a value with a type of its own and one renderer (`DESIGN.md` §14, *Paths, text and order*).

The package depends on GHC's boot libraries only, and its oracle is `model-differential` in `cabal-parsing-description`: which files the model refuses must not move.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `parsePackage` and `parseBuildInfo` give `Validation (NonEmpty e)` for an error type of `latti-package`'s own, with one renderer; an error says which field or section it is about where the parser knows
- [ ] #2 No function of `latti-package` returns `Either String`
- [ ] #3 `model-differential` reports the same refusals as before on the Hackage index and on the cabal repository, with the index state in the notes
- [ ] #4 The messages `latti` shows for a workspace package's errors are unchanged, or each change is in the notes
- [ ] #5 `latti-package` still depends on GHC's boot libraries only
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
