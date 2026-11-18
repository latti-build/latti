---
id: TASK-14
title: Design cancellation and error reporting through suspension
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:12:00Z'
labels:
  - engine
milestone: m-0
dependencies: []
type: spike
ordinal: 103000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-engine` has error propagation and no cancellation, and `DESIGN.md` §11 does not say how either flows through suspension, where a task waits on another's result. A question M0 must answer.

What is expected of the design: an interrupt cancels the running actions and their processes, on Linux and on Windows, and the traces a cancelled build leaves are ones the next build uses.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §11 says how cancellation and errors flow through suspension, as planned
- [ ] #2 Actionable feature tasks that build the design are created in the backlog, and whatever depended on this spike depends on them
<!-- AC:END -->
