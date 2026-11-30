---
id: TASK-26
title: >-
  `dependencies:` in the project file: resolved, locked, built and exposed by
  `latti run`
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:24:45Z'
labels:
  - environment
  - project
dependencies: []
type: feature
ordinal: 107000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A project needs packages that no workspace package depends on: a library to try in `latti run ghci`, a tool to run, a fork that replaces a package for the whole project. `DESIGN.md` §4 gives the project file a `dependencies:` field for them, with the entry syntax of `packages:`, and §13 puts its entries in the environment that `latti run` exposes. The one field covers cargo's `[patch]` and uv's project dependencies.

`latti` does not read the field. `Latti.ProjectFile` reads `packages:`, `with-compiler:`, `constraints:`, `allow-newer:` and `allow-older:` and rejects every other field (`latti/src/Latti/ProjectFile.hs`), and `Latti.Run` says in its header that there is no `dependencies:` (`latti/src/Latti/Run.hs`). The kinds of entry are the ones `packages:` reads, a path and `hackage:NAME[@VERSION]`.

The field does not wait for the store. `latti run` already writes a GHC environment file, under `.latti/cache/environments/` and named by the digest of its contents (`latti/README.md`, "Where it departs"), and the entries join that file.

Shadowing is the part that reaches resolution. The entries sit above the index in the source order (`DESIGN.md` §5, "Package sources"), so a path entry named `text` replaces the index's `text` for every package of the plan. A workspace package at a path already shadows the index (`latti/src/Latti/Solve.hs`, where `releases` is built); an entry of `dependencies:` is the second source that does, and the first that is not a target. The order is one for the project, so an entry shadows in every namespace: a Setup or a build tool that depends on the name gets the entry too (`DESIGN.md` §5, "Package sources").
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 In a project whose project file has no `packages:` and has `dependencies: hackage:NAME`, `latti run ghci` can import a module of NAME
- [ ] #2 An executable of an entry is found by `latti run`, after the executables of workspace packages and before the PATH
- [ ] #3 A path entry shadows the package of the same name in the index: every package of the plan that depends on that name is built against the entry
- [ ] #4 The entries are in `latti.lock`, and `latti run --locked` builds them from it without solving
- [ ] #5 An entry matches no target pattern, and its test suites and benchmarks are not built
- [ ] #6 `latti-projects` has a fixture with an entry by name and a path entry that shadows the index
- [ ] #7 A path entry also shadows for a Setup's and a build tool's dependencies: a Setup or a tool that depends on that name is built against the entry
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
