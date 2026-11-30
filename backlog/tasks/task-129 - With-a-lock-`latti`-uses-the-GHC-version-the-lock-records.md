---
id: TASK-129
title: With a lock, `latti` uses the GHC version the lock records
status: To Do
assignee: []
created_date: '2026-11-30T09:05:05Z'
updated_date: '2026-11-30T09:18:20Z'
labels:
  - toolchain
dependencies: []
type: feature
ordinal: 184700
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §10 ("Toolchain provisioning"): "Lattice records the GHC version in the lock, and a pinned version resolves through ghcup's lookup on a fresh machine." The lock does record the compiler, in its header (`lockCompiler`), but `latti` never chooses the compiler from it: the compiler is the one `-w` or `with-compiler:` names, or else the `ghc` on `PATH`, and a lock for another compiler is a mismatch (`planFromLock` in `Latti.LockedPlan`), which `latti lock` solves around and `--locked` refuses. Nothing in `latti/src` looks a version up through ghcup.

So a checkout with a lock for one GHC, on a machine whose `ghc` is another, resolves again or fails, though the right GHC may be installed beside it. Anyone with several GHCs installed meets it, and so does CI.

Discovery is `Latti.Toolchain`'s; the shape of a toolchain description is undecided (TASK-21), and this does not wait for it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 With a lock, and neither `-w` nor `with-compiler:`, `latti` builds with the GHC version the lock records, found through ghcup's lookup, whatever `ghc` is first on `PATH`
- [ ] #2 When that version is not installed, `latti` says so, naming the version and the `ghcup` command that installs it
- [ ] #3 `-w` and `with-compiler:` still choose the compiler, and one that is not the lock's is the mismatch `DESIGN.md` §5 has
- [ ] #4 A test plans from a lock with another GHC first on `PATH`
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
