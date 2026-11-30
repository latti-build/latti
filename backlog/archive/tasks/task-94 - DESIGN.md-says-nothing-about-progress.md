---
id: TASK-94
title: DESIGN.md says nothing about progress
status: Done
assignee:
  - '@claude'
created_date: '2026-11-24T07:59:28Z'
updated_date: '2026-11-24T08:33:30Z'
labels: []
dependencies: []
type: docs
ordinal: 162000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` acts as a second task manager. It marks every item as implemented, partial, planned or open; §16 lists the open questions with their options, what settles each and when, which is what a spike holds; §17 lists what the prototype does differently, which is the work that remains; and the Definition of Done makes every task move an item's status, so every task edits the document whether or not the design changed. The same fact is then kept in two places and drifts.

`DESIGN.md` states the design and nothing about progress. What is built, what remains and what is undecided are the backlog's. Rejected alternatives and non-goals stay in `DESIGN.md`: they are design.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `DESIGN.md` has no §16: every open question is a spike, and where the design has a hole, one line in the section names the spike
- [x] #2 `DESIGN.md` has no §17: what the prototype does is in `latti/README.md`, and every departure that is to be removed is a task
- [x] #3 `DESIGN.md` has no status markers (implemented, partial, planned, open), and no sentence saying what is or is not built
- [x] #4 `CLAUDE.md`, the Definition of Done and the tasks' criteria say that `DESIGN.md` changes only when the design does
- [x] #5 No file cites `DESIGN.md` §16 or §17
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Open questions as spikes; §16 removed (subtask 1).
2. The prototype's departures in `latti/README.md` and in tasks; §17 removed (subtask 2).
3. The status markers removed from §1 to §15, with a task or a spike for whatever a marker was the only record of (subtask 3).
4. The rules: `CLAUDE.md`, the Definition of Done default and the item each task carries (subtask 4).
<!-- SECTION:PLAN:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
`DESIGN.md` states the design and nothing about progress: no §16, no §17, no status markers, 3,294 lines from 4,046. Open questions are spikes, what the prototype does is in `latti/README.md`, and what remained recorded only in `DESIGN.md` is tasks (TASK-95 to TASK-113) and drafts (DRAFT-2 to DRAFT-4). `CLAUDE.md` and the Definition of Done say that `DESIGN.md` changes only when the design does. Verified: `cabal build all`; `cabal test all` (14 suites pass); `sh bootstrap/check.sh` (the export is the fixpoint, unchanged); `cabal run latti-projects` (8 projects ok); `backlog doctor` and the model check clean.

To review: the new tasks were written from `DESIGN.md`'s text and are coarse; TASK-110 (profiles) and TASK-112 (Configure) most of all. DRAFT-4 lists three designed items whose state in the code was not checked.
<!-- SECTION:FINAL_SUMMARY:END -->
