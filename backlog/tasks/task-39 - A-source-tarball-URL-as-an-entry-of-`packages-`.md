---
id: TASK-39
title: A source tarball URL as an entry of `packages:`
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:12:47Z'
labels:
  - sources
  - project
dependencies: []
type: feature
ordinal: 88000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A project sometimes needs a package that is neither on Hackage nor in the checkout: the sdist of a release candidate, a release asset of a fork. cabal-install takes a tarball URL in `packages:`, and `DESIGN.md` §4 keeps it as the entry `https://…/NAME-VERSION.tar.gz`; §5 has the lock record the source as `url URL` with the tarball's hash, so that every machine builds the same bytes.

`latti` reads two kinds of entry, a path and `hackage:NAME[@VERSION]` (`PackageEntry` in `latti/src/Latti/ProjectFile.hs`), and refuses a URL as an unknown scheme. cabal-install's code for tarball locations was not carried over (`latti/README.md`, "What was taken from cabal-install, and what changed"). What exists to build on: a fetch is already an action with a URL and a SHA-256 (`Fetch` in `latti/src/Latti/Export.hs`), and the check of a tarball against the lock before it is unpacked (§5) is the one a Hackage tarball gets.

Whether such an entry is a workspace package in every respect (its test suites built by `latti build`, a home unit in a session) is undecided (TASK-97). That does not hold this task up: until it closes, the entry behaves as a `hackage:NAME` entry does.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A project with `packages: https://HOST/PATH/NAME-VERSION.tar.gz` builds that package, fetched from the URL
- [ ] #2 `latti.lock` records the entry with the source `url URL` and the SHA-256 of the tarball
- [ ] #3 With the lock, a tarball at the URL with another hash fails the build, and the error names both hashes
- [ ] #4 A `latti-projects` fixture builds such a project, and its Ninja export builds it too
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
