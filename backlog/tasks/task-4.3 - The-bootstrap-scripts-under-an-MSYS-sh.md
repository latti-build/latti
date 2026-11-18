---
id: TASK-4.3
title: The bootstrap scripts under an MSYS sh
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - windows
  - repo-ci
dependencies: []
parent_task_id: TASK-4
type: chore
ordinal: 28000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`bootstrap/bootstrap.sh`, `bootstrap/export.sh` and `bootstrap/check.sh` have run on Linux only, and the export's generated scripts need `sh` on Windows.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `bootstrap.sh`, `export.sh` and `check.sh` run under an MSYS `sh` on Windows
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
