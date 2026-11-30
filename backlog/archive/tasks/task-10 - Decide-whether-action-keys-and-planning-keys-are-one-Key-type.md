---
id: TASK-10
title: Decide whether action keys and planning keys are one Key type
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:13:28Z'
labels:
  - engine
milestone: m-5
dependencies: []
type: spike
ordinal: 102000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Whether an action's key and a planning key (`Latti.Engine.Task`) are one `Key` type behind one scheduler and one `Store`, or two layers that share the trace database. A planning task that fetches an action's output (programs that run at analysis time, TASK-96) needs the first. A question M0 must answer; it bears on the typed keys (TASK-11).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §11 says whether an action's key and a planning key are one `Key` type, and what a planning task that fetches an action's output does
- [ ] #2 The typed keys (TASK-11) are rewritten to what was decided, and actionable feature tasks are created for what it adds
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Not done. Archived: the question is not independent. `DESIGN.md` §11 ("Planning tasks") already has planning tasks share the scheduler's discipline, the store and the trace database with actions, and leaves open only a planning task that fetches an action's output, under TASK-96; whether the two kinds of key are one key space follows from that answer, and is asked there.
<!-- SECTION:NOTES:END -->
