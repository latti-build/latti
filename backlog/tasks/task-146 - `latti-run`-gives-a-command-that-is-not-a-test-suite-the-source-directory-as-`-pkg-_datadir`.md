---
id: TASK-146
title: >-
  `latti run` gives a command that is not a test suite the source directory as
  `<pkg>_datadir`
status: To Do
assignee: []
created_date: '2026-11-30T09:24:28Z'
labels:
  - cli
  - environment
dependencies: []
type: bug
ordinal: 173500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A workspace program that reads its data files through `Paths_<pkg>` is given the wrong directory by `latti run`. `DESIGN.md` §13 (`latti run`, *Variables*) sets `<pkg>_datadir`, for each workspace package, to the package's source directory when the command is not a test suite, so that data files are read live, as `cabal run` does; a test suite, under `latti test` or `latti run pkg:test:foo`, sees the unit's copied `data/`, so that it reads what a dependent of the package would.

Observed: `latti run` gives every command the unit's copied `data/`, as `latti test` and the export's test runs do (`dataDirsEnvironment`, used by `latti/src/Latti/Run.hs`; `latti/README.md`, "Is it the design?"). A long-running program does not see an edit to a data file until the next build, and a file under `data-dir` that `data-files` does not list is missing.

Expected: the source directory for a command that is not a test suite, and the copied `data/` for a test suite however it is started.

To reproduce: in a workspace package with `data-files`, run an executable that prints `getDataDir` with `latti run`; it prints a path under the build directory.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 For a command that is not a test suite, `latti run` sets each workspace package's `<pkg>_datadir` to its `data-dir` under the package's source directory
- [ ] #2 `latti test` and `latti run pkg:test:NAME` give the test suite the unit's copied `data/`, and so do the export's test runs
- [ ] #3 A `latti-projects` fixture with `data-files` checks both: an executable run by `latti run` reads its data file from the source directory, and the test suite cannot read a file under `data-dir` that `data-files` does not list
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
