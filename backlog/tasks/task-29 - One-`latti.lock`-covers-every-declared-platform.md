---
id: TASK-29
title: One `latti.lock` covers every declared platform
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:14:15Z'
labels:
  - solver
milestone: m-6
dependencies:
  - TASK-28
type: feature
ordinal: 78000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti.lock` is committed and shared by everyone who builds the project, on Linux, macOS and Windows (`DESIGN.md` §5, "Universal resolution"; Windows is tier 1, §14). `latti` resolves for the platform it runs on only. The solver's reduction takes one platform (`wPlatform` in `latti/src/Latti/Solve.hs`), the `platforms:` header of the lock holds that one (`lockPlatforms = [pkgConfigPlatform]` in `latti/src/Latti/Locking.hs`), and planning from a lock on a platform its header does not list is a mismatch, already reported (`latti/src/Latti/LockedPlan.hs`: "latti.lock covers …, not …"). So the lock written on Linux is not the lock of a Windows checkout: for this repository the Windows plan adds `temporary` and `zlib-clib`, which the committed lock does not hold, and `--locked` fails there. The bootstrap export committed for Windows waits for exactly that (TASK-69).

The design: within a namespace, one version per package, one assignment of automatic flags and one compiler for every declared platform. `os()` and `arch()` conditionals resolve as the union of their dependencies; `impl()` is evaluated against the one compiler. The solver is `pubgrub-cabal`, which `latti` takes from Hackage (`latti/latti.cabal`), so a change to its reduction is a release of the sibling repository `../pubgrub-hs` before `latti` can use it.

Not here: rejecting a version that cannot build on a declared platform, and the error for platforms that ask for incompatible versions (TASK-123). Without them a lock can hold a version that fails to build on one platform, as it can today on every platform but the one that wrote it.

CI's Windows job builds `latti` with cabal and runs `latti --version`, and nothing else of it (`.github/workflows/ci.yml`, the `test` job). Planning from the lock is what this task's check on Windows needs; a build by `latti` on Windows is not needed for it.

Depends on TASK-28: the declared platforms, their default and the field that narrows them, are what the lock's header lists and what the resolution covers.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti lock` writes a `platforms:` header that lists every declared platform, whichever of them it runs on
- [ ] #2 The lock holds the packages that any declared platform needs: written on Linux for this repository, it has the entries the Windows plan adds (`temporary`, `zlib-clib`)
- [ ] #3 On Windows, `latti lock --locked` succeeds on this repository with the lock committed from Linux: the plan comes from the lock without solving, and the lock would not change. CI runs it
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
