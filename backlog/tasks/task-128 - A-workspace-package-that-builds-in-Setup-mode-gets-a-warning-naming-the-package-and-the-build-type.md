---
id: TASK-128
title: >-
  A workspace package that builds in Setup mode gets a warning naming the
  package and the build type
status: To Do
assignee: []
created_date: '2026-11-30T09:05:05Z'
updated_date: '2026-11-30T09:11:51Z'
labels:
  - setup
  - cli
dependencies: []
type: feature
ordinal: 184500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §3 intends Setup mode for packages built into the store, and lets a workspace package use it "with a warning naming the package and the build type, because it loses per-module builds, the worker and the watch loop". `latti` builds a Custom or Hooks workspace package through its Setup executable and says nothing: no warning in `latti/src` names a build type. The author of such a package is who the warning is for: it says why their package rebuilds whole where the others do not, and which field to change.

Today every component compiles with one `ghc --make`, so what the warning names is lost only once workspace packages compile per module; the warning is correct before that.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Planning a project with a workspace package that builds in Setup mode warns once for that package, naming the package and its build type
- [ ] #2 A dependency that builds in Setup mode gets no warning
- [ ] #3 The warning changes no exit status and is a message of `--message-format json`
- [ ] #4 A test checks the warning on `latti/test/projects/custom`, and that a project of Simple packages gets none
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
