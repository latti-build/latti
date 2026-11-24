---
id: TASK-22
title: Environments as store outputs
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:14:21Z'
labels:
  - environment
milestone: m-1
dependencies:
  - TASK-12
type: feature
ordinal: 71000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti/` has `latti run`'s command resolution, PATH and variable assembly, spawn and exit status (`DESIGN.md` §13), over an environment file under `.latti/`.

Left: environments as store outputs named by their contents (`DESIGN.md` §9): a package database pointing into the store, a GHC environment file exposing the workspace libraries and the direct dependencies of every workspace component, and hard-linked binaries; one per invocation shape (an executable's closure, the whole workspace). M1 needs `latti run EXE` building only the executable's closure into its own environment in the store, and `latti run ghci` against the workspace library and the boot libraries. `dependencies:` and `--with` packages and the lease are TASK-26.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 An environment is a store output named by its contents: a package database pointing into the store, a GHC environment file, hard-linked binaries
- [ ] #2 `latti run EXE` builds only the executable's closure, into its own environment
- [ ] #3 `latti run ghci` sees the workspace library and the boot libraries
- [ ] #4 No environment file is written under `.latti/`
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
