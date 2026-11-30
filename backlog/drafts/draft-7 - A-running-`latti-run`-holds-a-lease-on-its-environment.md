---
id: DRAFT-7
title: A running `latti run` holds a lease on its environment
status: Draft
assignee: []
created_date: '2026-11-30T09:05:18Z'
updated_date: '2026-11-30T09:18:20Z'
labels:
  - environment
dependencies: []
type: feature
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §9 has environments as store outputs, collected by age, and §13 has a running `latti run` hold a lease on its environment, so that collection does not take the environment from under the command; it is one of the reasons `latti run` spawns and waits rather than replacing its process. Today nothing collects and nothing holds a lease: the environment file is in the project's cache directory (`latti/src/Latti/Run.hs`, the module header).

It waits for two things. How a lease is represented is undecided (TASK-98). And there is nothing to lease until an environment is a store output that collection can remove, which waits for a unit's outputs to be kept in the store.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 An environment that a running `latti run` uses is not collected while the command runs, and can be collected once it has exited
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
