---
id: TASK-154
title: Two runs of a test suite at once do not share a scratch directory
status: To Do
assignee: []
created_date: '2026-11-30T13:39:05Z'
updated_date: '2026-12-02T04:02:15Z'
labels:
  - repo-ci
dependencies: []
priority: high
type: chore
ordinal: 161500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Five test suites write to a directory with a fixed name under the temporary directory and delete it when they start and when they end: `latti-engine-task-test` and `latti-engine-test` (`latti-engine/test`), `latti-workspace-test` and `latti-listing-test` (`latti/test`), `latti-hackage-store-test` (`latti-hackage/test`). Two runs at once, from two checkouts or two jj workspaces of the repository, remove each other's files.

Observed: the `task` suite of `latti-engine` started twice at the same moment, six times over: one of the two runs failed every time.

It bites when several workspaces of the repository are built and tested in parallel, which is how agents work on separate tasks, and it would bite a CI runner that shares its temporary directory between jobs. The failure reads as a bug in the code under test.

`latti-projects` shares its scratch directory on purpose, to keep its package cache between runs, and says so; it is run by hand and not by `cabal test`, and is not part of this.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Each of the five suites makes a scratch directory of its own for the run, and removes it at the end
- [ ] #2 Each of the five suites, started twice at the same moment, passes in both runs, ten times over
- [ ] #3 No suite run by `cabal test` names a fixed directory under the temporary directory (`rg` over the test sources, in the notes)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
