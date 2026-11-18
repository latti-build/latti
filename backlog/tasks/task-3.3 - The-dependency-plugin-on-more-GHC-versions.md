---
id: TASK-3.3
title: The dependency plugin on more GHC versions
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - module-graph
  - repo-ci
dependencies: []
parent_task_id: TASK-3
type: feature
ordinal: 23000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The plugin compiles on GHC `^>= 9.12` only; on any other compiler the discovery edge is `ghc -M`. The `MIN_VERSION_ghc` range in the plugin's source widens, and CI compiles it per GHC.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The plugin's source compiles, by `MIN_VERSION_ghc`, on each GHC version Lattice supports
- [ ] #2 CI compiles the plugin per GHC
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
