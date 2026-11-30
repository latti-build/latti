---
id: TASK-125
title: A git repository as an entry of `packages:`
status: To Do
assignee: []
created_date: '2026-11-30T09:05:04Z'
updated_date: '2026-11-30T09:12:48Z'
labels:
  - sources
  - project
dependencies: []
type: feature
ordinal: 88500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The usual way to depend on a fix that is not released is a git repository at a commit: cabal's `source-repository-package`, cargo's `git` dependencies, uv's `git+https` requirements. `DESIGN.md` §4 has it as the `packages:` entry `git+https://HOST/REPO@REF#subdirectory=PATH`, with `@REF` optional (the default branch) and the fragment optional (the repository root), and §5 has the lock record the source as `git URL` with the commit, so that a branch that moves does not move the build.

`latti` reads no such entry: `PackageEntry` in `latti/src/Latti/ProjectFile.hs` is a path or `hackage:NAME[@VERSION]`, and cabal-install's `source-repository-package` code was not carried over (`latti/README.md`, "What was taken from cabal-install, and what changed").

`DESIGN.md` does not say how a repository is fetched: by the `git` program, as uv and cabal-install do, or by a library, as cargo does by default. §5's rule that HTTP is in-process names the index, tarballs and URL sources, and is silent on git. This task decides it and writes it in §5. It is two-way, since nothing a user writes depends on it. Two things go with the decision: what is checked of a checkout, since the commit is the only pin a git entry has, where a tarball has a hash; and how the Ninja export fetches a repository, since the export runs with latti absent and fetches tarballs with `curl` (`latti/README.md`, "`latti plan`").

Whether such an entry is a workspace package in every respect (its test suites built by `latti build`, a home unit in a session) is undecided (TASK-97). That does not hold this task up: until it closes, the entry behaves as a `hackage:NAME` entry does.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A project with `packages: git+https://HOST/REPO@REF` builds the package at that ref, and with `#subdirectory=PATH` the package in that directory of the repository
- [ ] #2 Without `@REF`, the default branch is taken
- [ ] #3 `latti.lock` records the entry with the source `git URL` and the commit, and with the lock that commit is built after the ref has moved
- [ ] #4 `DESIGN.md` §5 says how a git repository is fetched and what is checked of the checkout
- [ ] #5 A `latti-projects` fixture builds a project with a git entry, and its Ninja export builds it too
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
