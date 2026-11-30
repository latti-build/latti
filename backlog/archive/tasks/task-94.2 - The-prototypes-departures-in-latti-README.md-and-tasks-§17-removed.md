---
id: TASK-94.2
title: The prototype's departures in latti/README.md and tasks, §17 removed
status: Done
assignee:
  - '@claude'
created_date: '2026-11-24T07:59:29Z'
updated_date: '2026-11-24T08:33:28Z'
labels: []
dependencies: []
parent_task_id: TASK-94
type: docs
ordinal: 164000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
§17 says what the `latti` package does differently from the design: 20 items over 479 lines. What the prototype is belongs in `latti/README.md`, which already lists how it differs from cabal-install; what is to be removed of it is work, and belongs in tasks.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 What §17 says the prototype is and does is in `latti/README.md`
- [x] #2 Every departure of §17 that is to be removed has a task
- [x] #3 `DESIGN.md` has no §17, and no file cites it
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
§17 moved whole into `latti/README.md`: its two lists as "Is it the design?", after "Is it cabal-install?", and "Self-hosting" under "Building". The alternatives "Self-hosting" rejected, about naming boot packages by unit id, are design and moved to `DESIGN.md` §13.

Departures that had no task, and the ones made for them: HTTP through cabal-install's transports, TASK-109; Configure per unit, TASK-112; a release the model refuses or cannot configure, TASK-108 (a spike: §5 has no rule); the inherited extension check, TASK-113. The others already had theirs, which the README names beside each departure.

References to §17 in scripts, `mise.toml`, `cabal.project`, code comments and tasks point at `latti/README.md`.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
§17 is gone from `DESIGN.md`. What the prototype is and does, and where it departs from the design, is in `latti/README.md` ("Is it the design?", "Self-hosting"), and every departure that is to be removed has a task. No file but this task and its siblings mentions §17. Verified: `cabal build all`; `cabal test all` (14 suites pass); `sh bootstrap/check.sh` (the export is the fixpoint, unchanged); `cabal run latti-projects` (8 projects ok); `backlog doctor` and the model check clean.
<!-- SECTION:FINAL_SUMMARY:END -->
