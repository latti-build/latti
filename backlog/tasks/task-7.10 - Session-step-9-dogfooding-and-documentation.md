---
id: TASK-7.10
title: 'Session step 9: dogfooding and documentation'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - windows
dependencies:
  - TASK-7.9
parent_task_id: TASK-7
type: docs
ordinal: 100000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The session is used on this repository once its tests pass on it (TASK-7.9), and documented. On the Windows VM, `-working-dir` with drive letters and the `shell:` form under `cmd.exe` are what is untested.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 This repository has a `hie.yaml` using the helper
- [ ] #2 `latti/README.md` lists the two commands with their departures from `DESIGN.md`, and the session's place among the build directory's caches
- [ ] #3 With the user's agreement, the `DESIGN.md` §13 entry moves from open to implemented
- [ ] #4 The Windows VM runs step 8's fixtures
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
