---
id: TASK-29
title: One `latti.lock` covers every declared platform
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-12-02T04:02:11Z'
labels:
  - solver
milestone: m-10
dependencies:
  - TASK-155
  - TASK-95
type: feature
ordinal: 78000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti.lock` is committed and shared by everyone who builds the project, on Linux, macOS and Windows (`DESIGN.md` §5, "Universal resolution"; Windows is tier 1, §14). `latti` resolves for the platform it runs on only. The solver's reduction takes one platform (`wPlatform` in `latti/src/Latti/Solve.hs`), the `platforms:` header of the lock holds that one (`lockPlatforms = [pkgConfigPlatform]` in `latti/src/Latti/Locking.hs`), and planning from a lock on a platform its header does not list is a mismatch, already reported (`latti/src/Latti/LockedPlan.hs`: "latti.lock covers …, not …"). So the lock written on Linux is not the lock of a Windows checkout: for this repository the Windows plan adds `temporary` and `zlib-clib`, which the committed lock does not hold, and `--locked` fails there. The bootstrap export committed for Windows waits for exactly that (TASK-69).

The design: within a namespace, one version per package, one assignment of automatic flags and one compiler for every declared platform. `os()` and `arch()` conditionals resolve as the union of their dependencies; `impl()` is evaluated against the one compiler. The solver is `pubgrub-cabal`, which `latti` takes from Hackage (`latti/latti.cabal`), so a change to its reduction is a release of the sibling repository `../pubgrub-hs` before `latti` can use it.

The declared platforms (`DESIGN.md` §5, "Declared platforms") are the project file's `platforms:` or, with no field, the default six: `aarch64-linux`, `aarch64-osx`, `aarch64-windows`, `x86_64-linux`, `x86_64-osx`, `x86_64-windows`. The default does not depend on the machine, so a project file gives the same lock whoever writes it. The header of the lock is the declared set, sorted by spelling (it is "in the order given" in `Latti.Lock` today), and a lock whose header is another set does not fit the project: it is solved around like any other mismatch, and `--locked` fails. That rule takes the place of the test that the header holds the platform `latti` runs on; whether that platform is declared at all is another check, before planning (TASK-156).

Resolving for Windows on a Linux machine needs to know which packages GHC ships on Windows (`Win32`, and no `unix`). The solver prefers the packages installed with the compiler, it sees the global package db of the machine it runs on only, and an installed choice is not a lock entry (`DESIGN.md` §5, "Installed packages"). Whether installed choices are recorded, or which installed packages resolution sees, is TASK-95, and what the resolution for another platform takes as installed follows from its answer.

Not here: rejecting a version that cannot build on a declared platform, and the error for platforms that ask for incompatible versions (TASK-123). Without them a lock can hold a version that fails to build on one platform, as it can today on every platform but the one that wrote it.

CI's Windows job builds `latti` with cabal and runs `latti --version`, and nothing else of it (`.github/workflows/ci.yml`, the `test` job). Planning from the lock is what this task's check on Windows needs; a build by `latti` on Windows is not needed for it.

Depends on TASK-155: the declared platforms are those of the project file's `platforms:` when it has the field, so the header and the resolution follow it; without the field read, only the default set can be shown.
Depends on TASK-95: what a resolution for a platform other than the machine's takes as installed, and whether the lock records an installed choice, is that spike's answer, and the lock's format follows it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti lock` writes a `platforms:` header that is the declared platforms, sorted by spelling, whichever of them it runs on: the six of `DESIGN.md` §5 for a project with no `platforms:` field, those of the field for a project with one
- [ ] #2 The lock holds the packages that any declared platform needs: written on Linux for this repository, it has the entries the Windows plan adds (`temporary`, `zlib-clib`)
- [ ] #3 A project that declares `platforms: x86_64-linux aarch64-linux` gets a lock with no entry that only another platform needs
- [ ] #4 A lock whose `platforms:` header is not the declared platforms does not fit: `latti lock` solves around it, holding the locked versions, and writes the header anew, and `latti lock --locked` fails and names both sets
- [ ] #5 On Windows and on macOS, `latti lock --locked` succeeds on this repository with the lock committed from Linux: the plan comes from the lock without solving, and the lock would not change. CI runs it on both
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
