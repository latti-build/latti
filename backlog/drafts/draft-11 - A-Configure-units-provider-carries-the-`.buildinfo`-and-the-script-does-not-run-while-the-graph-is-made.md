---
id: DRAFT-11
title: >-
  A Configure unit's provider carries the `.buildinfo`, and the script does not
  run while the graph is made
status: Draft
assignee: []
created_date: '2026-11-30T09:05:19Z'
updated_date: '2026-11-30T09:14:18Z'
labels:
  - graph-constructor
  - setup
dependencies: []
type: enhancement
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §3 and §8: the provider of a Configure unit carries the `.buildinfo` as an artifact, and its register node reads it, so that what the script adds to `extra-libraries` and `ld-options` reaches the registration record through the file, and the dependents through the record. `latti` runs the script while the graph is made, renders the record then, from the `.buildinfo` that run wrote, and its dependents see the file only through the registered record (`latti/README.md`, "Is it the design?"). The script running while the graph is made is what keeps a Configure unit outside the planning tasks (TASK-59).

Waits for TASK-136: how the compile and link nodes take what the `.buildinfo` adds once the script runs only as an action. Written as a task when that is answered.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The script does not run while the graph is made: the provider of a Configure unit carries the `.buildinfo` as an artifact, and the register node reads it
- [ ] #2 The `configure` fixture and `network` build, and the committed exports are rewritten in the same commit
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
