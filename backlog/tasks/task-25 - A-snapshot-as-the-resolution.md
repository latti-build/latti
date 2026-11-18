---
id: TASK-25
title: Design the snapshot as the resolution, and the field naming it
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:12:00Z'
labels:
  - solver
  - project
milestone: m-2
dependencies: []
type: spike
ordinal: 106000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
M2 proves package sources, the store for dependencies and the environment without a solver: a snapshot is the resolution, the degenerate case of `DESIGN.md` §5. The project-file field naming a snapshot is open (`DESIGN.md` §16, item 12), and its name is one-way once documented.

What is expected of the design: a project names a snapshot, and its resolution is the snapshot's versions, with no solve. Stackage's own format is TASK-40.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §4 has the field naming a snapshot, as planned
- [ ] #2 `DESIGN.md` §5 says how a snapshot is the resolution: the snapshot's versions, with no solve
- [ ] #3 Actionable feature tasks that build the design are created in the backlog, and whatever depended on this spike depends on them
<!-- AC:END -->
