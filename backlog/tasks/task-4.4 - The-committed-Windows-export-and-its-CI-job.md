---
id: TASK-4.4
title: The committed Windows export and its CI job
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T08:47:00Z'
labels:
  - windows
  - repo-ci
dependencies:
  - TASK-4.1
  - TASK-4.3
  - TASK-29
parent_task_id: TASK-4
ordinal: 29000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The export is made with `--locked`, and `latti.lock` covers the host's platform only: on Windows the plan adds `temporary` and `zlib-clib`. So a committed Windows export waits for a lock that covers Windows (`DESIGN.md` §5, universal resolution, TASK-29; §16, item 2).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A Windows export is committed under `bootstrap/`, made with `--locked` from the one `latti.lock`
- [ ] #2 The `bootstrap` workflow has a Windows job, and its fixpoint check passes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
