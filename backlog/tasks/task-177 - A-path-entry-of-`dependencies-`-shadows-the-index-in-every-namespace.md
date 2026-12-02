---
id: TASK-177
title: A path entry of `dependencies:` shadows the index in every namespace
status: To Do
assignee: []
created_date: '2026-12-02T04:02:12Z'
labels:
  - environment
  - project
  - solver
dependencies:
  - TASK-26
type: feature
ordinal: 107050
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A project sometimes needs its own copy of a package for the whole plan: a fork of `text` with a fix, to be used by every package that depends on `text` and not only by the workspace packages. `DESIGN.md` §4 gives the project file's `dependencies:` field for it, with the entry syntax of `packages:`, and the one field covers cargo's `[patch]`. `latti` reads the field's entries by name (TASK-26) and refuses a path entry.

Shadowing is the part that reaches resolution. The entries sit above the index in the source order (`DESIGN.md` §5, "Package sources"), so a path entry named `text` replaces the index's `text` for every package of the plan. A workspace package at a path already shadows the index (`latti/src/Latti/Solve.hs`, where `releases` is built); an entry of `dependencies:` is the second source that does, and the first that is not a target. The order is one for the project, so an entry shadows in every namespace: a Setup or a build tool that depends on the name gets the entry too (`DESIGN.md` §5, "Package sources").

Depends on TASK-26: the field is read, and its entries are resolved, locked, built and exposed by `latti run`; this adds the kind of entry that shadows.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A path entry of `dependencies:` is read, built and exposed by `latti run` as an entry by name is, and it matches no target pattern
- [ ] #2 A path entry shadows the package of the same name in the index: every package of the plan that depends on that name is built against the entry
- [ ] #3 A path entry also shadows for a Setup's and a build tool's dependencies: a Setup or a tool that depends on that name is built against the entry
- [ ] #4 The entry is in `latti.lock` with its path as its source, and `latti run --locked` builds it from the lock without solving
- [ ] #5 `latti-projects` has a fixture with a path entry that shadows a package of the index which another dependency of the project depends on
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
