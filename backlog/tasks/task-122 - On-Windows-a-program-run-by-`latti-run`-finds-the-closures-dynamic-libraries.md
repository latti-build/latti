---
id: TASK-122
title: On Windows, a program run by `latti run` finds the closure's dynamic libraries
status: To Do
assignee: []
created_date: '2026-11-30T09:05:02Z'
updated_date: '2026-11-30T09:14:15Z'
labels:
  - environment
  - windows
dependencies:
  - TASK-66
type: feature
ordinal: 107200
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
On Windows a program finds its DLLs through `PATH`; there is no rpath. A program that `latti run` starts, a workspace executable or a `ghci` loading a package, fails to start or to load when a package of its closure names a directory of DLLs in `extra-lib-dirs` and that directory is not on `PATH`. `DESIGN.md` §13 has `latti run` put the closure's `extra-lib-dirs` on `PATH` on Windows, as cargo does for `cargo run` and `cargo test`, and Windows is tier 1 (§14).

`Latti.Run` sets `PATH` with the built executables first and adds nothing for libraries (`latti/src/Latti/Run.hs`).

Depends on TASK-66: the fixture that checks it is one of `latti-projects`', which has not run on Windows and which CI does not run there.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 On Windows, `latti run EXE` starts a workspace executable whose closure has a package with a DLL in a directory its `extra-lib-dirs` names, when that directory is not on the PATH latti was started with
- [ ] #2 On the other platforms, the PATH that `latti run` sets is what it was
- [ ] #3 A fixture checks the first on Windows, in CI
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
