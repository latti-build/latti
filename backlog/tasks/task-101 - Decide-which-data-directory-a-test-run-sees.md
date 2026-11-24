---
id: TASK-101
title: Decide which data directory a test run sees
status: To Do
assignee: []
created_date: '2026-11-24T07:59:32Z'
labels:
  - cli
dependencies: []
type: spike
ordinal: 173000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti run` points `<pkg>_datadir` at the source directory; a unit's dependents see the copied `data/`. Which one `latti test` and `latti run pkg:test:foo` give the test (`DESIGN.md` §13, §9). The `latti` package's test runs, in `latti test` and in the export, get the copied `data/`.

Two-way. It settles before `latti test` has users outside this repository.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §13 says which data directory `latti test` and `latti run pkg:test:foo` give a test
- [ ] #2 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->
