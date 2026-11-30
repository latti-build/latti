---
id: TASK-142
title: A repository package between two workspace packages is loaded from its source
status: To Do
assignee: []
created_date: '2026-11-30T09:05:09Z'
updated_date: '2026-11-30T09:12:04Z'
labels:
  - session
dependencies:
  - TASK-81
type: feature
ordinal: 150100
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A workspace package that overrides a package from a repository changes what a session must hold. A project that overrides `text` and depends on `aeson` has `aeson`, from Hackage, on a dependency path between two home units. GHC's closure rule (no unit that is not home may depend, transitively, on a home unit) makes `aeson` a home unit, loaded from its unpacked source. A built `aeson` would be compiled against a `text` that is not the one in the session, and would lose live edits in exactly the case where `text` is being edited (`DESIGN.md` §13, "Home units by GHC's closure rule"; it is cabal's rule, `cabal/doc/internal/multi-repl.md` in the cabal checkout). `latti ide hie-bios` (TASK-81) refuses such a project, naming the unit, so whoever patches a dependency in place has no editor session.

What exists. A dependency's tarball is unpacked under `.latti/src/` and built there as a checkout is (`latti/README.md`); `Latti.Build.ensureSources` fetches and unpacks what a plan needs. `Latti.Analysis.Sources.inventory` is told whether a component comes from a tarball.

A Custom or Hooks package and a unit of the compiler's db still cannot be home, and stay errors.

Depends on TASK-81: the home units, and the refusal this lifts for a repository's units that build in-library.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A unit from a repository that the closure rule makes home, and that builds in-library, is a home unit of the session: its sources are fetched and unpacked, and its unit file's `-working-dir` is its unpacked directory
- [ ] #2 The plan printout shows it as such ("home: depends on `text`, which is a workspace package")
- [ ] #3 A test of the selection covers a workspace package that overrides a package of a repository, with dependents from the repository
- [ ] #4 A new fixture: a workspace package overrides a Hackage package that another dependency of the project depends on; `latti ide hie-bios` makes that dependency home, and `ghc --make -fno-code` with the session succeeds
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
