---
id: TASK-42
title: Design latti tree, and what is left of output rendering
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:12:00Z'
labels:
  - cli
dependencies: []
type: spike
ordinal: 111000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti/` has `build`, `test`, `run`, `plan` with `--format json` and `--format ninja`, and `--message-format json` (`DESIGN.md` §13). Left of the CLI, besides `latti why` (TASK-33): `latti tree`, the target-level query that runs no compiler (`DESIGN.md` §11, open), and output rendering. The CLI grows with each milestone rather than as a milestone of its own. Coarse: split it when it is picked up.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §13 has `latti tree` as planned: the target-level query that prints the target graph with no compiler run
- [ ] #2 `DESIGN.md` §13 says what is left of output rendering
- [ ] #3 Actionable feature tasks that build the design are created in the backlog, and whatever depended on this spike depends on them
<!-- AC:END -->
