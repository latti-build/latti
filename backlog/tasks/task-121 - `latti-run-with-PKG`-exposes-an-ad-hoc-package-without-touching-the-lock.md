---
id: TASK-121
title: '`latti run --with PKG` exposes an ad hoc package without touching the lock'
status: To Do
assignee: []
created_date: '2026-11-30T09:05:02Z'
updated_date: '2026-11-30T09:12:04Z'
labels:
  - environment
  - cli
dependencies: []
type: feature
ordinal: 107100
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Someone who wants to try a package in `ghci`, or to run a one-off program with `latti run runghc Foo.hs`, should not have to add the package to a `.cabal` file or to the project file first. `DESIGN.md` §13 gives `latti run` a `--with PKG` flag for it, as `uv run --with` is: an ad hoc dependency, resolved with the lock held fixed, so that the project's own versions stay the ones in use, and never written to the lock. It is also what covers script header blocks, which are a non-goal (§15).

`latti run` has no `--with` (`latti/src/Latti/Run.hs`, the module header). What it can be built on is there: `Latti.Solve.resolveAroundLock` solves with every locked package held at its version, and `latti run` writes a GHC environment file per invocation, named by the digest of its contents, so a run with `--with` gets a file of its own and leaves the project's alone. The flag's spelling and its help are reviewed against clig.dev (the `cli-guidelines` skill).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti run --with PKG ghci` can import a module of PKG, in a project none of whose packages depends on PKG
- [ ] #2 An executable of PKG is found by `latti run --with PKG`, after the executables of workspace packages and before the PATH
- [ ] #3 Every package the lock pins keeps its locked version in that run, and `latti.lock` is byte for byte the same after it
- [ ] #4 A `--with` package that cannot be resolved with the locked versions held is an error naming the package and the locked package in its way
- [ ] #5 Outside a project, `--with` is an error that says it needs a project
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
