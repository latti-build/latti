---
id: TASK-10
title: Decide whether action keys and planning keys are one Key type
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T08:47:00Z'
labels:
  - engine
milestone: m-0
dependencies: []
type: spike
ordinal: 59000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Whether an action's key and a planning key (`Latti.Engine.Task`) are one `Key` type behind one scheduler and one `Store`, or two layers that share the trace database. A planning task that fetches an action's output (`DESIGN.md` §16, item 4: programs that run at analysis time) needs the first. A question M0 must answer, and the typed keys are built on the answer (TASK-11).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §11 says whether an action's key and a planning key are one `Key` type, and what a planning task that fetches an action's output does
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 The answer is in `DESIGN.md` §11, with its reason
<!-- DOD:END -->
