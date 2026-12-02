---
id: DRAFT-20
title: '`latti run`''s environment is a store output'
status: Draft
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-12-02T04:48:56Z'
labels:
  - environment
dependencies:
  - TASK-12
type: feature
ordinal: 71000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti run` builds what its program needs and runs it with `GHC_ENVIRONMENT` naming a package environment (`latti/src/Latti/Run.hs`). The environment is a file under the project, in `.latti/cache/environments/`, named by the digest of its contents, and it lists the package db of every unit that was built, not one assembled view (`latti/README.md`, "`latti run` has no store environment").

`DESIGN.md` §9 has an environment as a store output, named by the digests of its contents: a GHC package database whose entries point into the store, a GHC environment file, and a `bin/` of hard links. Being a cheap view, each invocation gets exactly the environment it needs (the closure of one executable, the whole workspace), cached like any other output and collected by age. Nothing in it can be stale, since a view holds only what was built for it, and one clone's environment serves another.

Who benefits: anyone running a program against the project (`latti run ghci`, an editor's GHC), who gets an environment that holds its closure and nothing else.

Packages added with `--with`, and the lease that keeps a running program's environment from collection, are not part of this.

Held because a package database whose entries point into the store needs a unit's outputs to be kept there, and a store shared by clones (TASK-12) still materialises them in each clone's build directory. It waits for a project to have no build directory of its own (`DESIGN.md` §9), which waits for where a project's own files live (TASK-98). It is written as a task when a unit's outputs are kept in the store.

Depends on TASK-12: an environment named by the digests of its contents, and shared between clones, needs the store that clones share.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 An environment is a directory of the store named by the digests of its contents: one GHC package database whose entries point into the store, a GHC environment file, and a `bin/` of hard-linked executables
- [ ] #2 `latti run EXE` and `latti run ghci` in one project get different environments: the first holds the closure of the executable and nothing else, the second the workspace libraries and the direct dependencies of every workspace component
- [ ] #3 A second `latti run` of the same command, with nothing changed, uses the environment that is there and writes nothing
- [ ] #4 Nothing is written under `.latti/cache/environments/`
- [ ] #5 It holds on Windows: executables are hard-linked, and there is no symbolic link (`DESIGN.md` §9, §14)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
