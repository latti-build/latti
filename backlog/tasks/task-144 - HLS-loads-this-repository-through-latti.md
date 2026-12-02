---
id: TASK-144
title: HLS loads this repository through latti
status: To Do
assignee: []
created_date: '2026-11-30T09:05:10Z'
updated_date: '2026-12-02T03:59:22Z'
labels:
  - session
milestone: m-11
dependencies:
  - TASK-81
type: chore
ordinal: 150300
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The maintainers of this repository edit it with HLS over cabal's build, while latti already builds the repository itself (`mise run bootstrap`). Using `latti ide hie-bios` (TASK-81) here is the first real use of the session on a project larger than a fixture: six packages; a sublibrary (`latti:cabal-reduce`); `mixins` that hide modules of `Cabal-syntax`; `PackageImports` naming a workspace package (`import "latti-parsing"`); a Template Haskell splice (`Latti.Plugin`); and over twenty executables, test suites and benchmarks, each a home unit.

`latti-projects` checks the helper's arguments with `ghc --make -fno-code`, and nothing in the repository runs HLS itself. A script does, locally, as the harnesses for real projects do (`harness/README.md`): not in `cabal test`, not in CI. It needs a `haskell-language-server` built for the project's GHC.

Depends on TASK-81: the helper.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 This repository has a `hie.yaml` using the helper
- [ ] #2 `harness/hls-session` runs `haskell-language-server` headless over a fixture and over this repository, with `hie.yaml` pointing at the helper, and checks that every file loads
- [ ] #3 `harness/README.md` says how to run it and what it needs, and that it is local only
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
