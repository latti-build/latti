---
id: TASK-101
title: Decide which data directory a test run sees
status: To Do
assignee: []
created_date: '2026-11-24T07:59:32Z'
updated_date: '2026-11-30T09:11:00Z'
labels:
  - cli
dependencies: []
type: spike
ordinal: 173000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §13 has `latti run` point `<pkg>_datadir` at the package's source directory, so that data files are read live, while a unit's dependents see the copied `data/` (§9). Which of the two `latti test` and `latti run pkg:test:foo` give a test is undecided.

`latti` gives the copied `data/` to all of them: to `latti run`, to `latti test` and to the export's test runs (`dataDirsEnvironment` in `Latti.ConcretePlan`, read by `Latti.Run`, `Latti.Analysis` and `Latti.Export`). So `latti run` departs from §13 today, whatever is decided here for a test.

Two-way. It settles before `latti test` has users outside this repository.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §13 says which data directory `latti test` and `latti run pkg:test:foo` give a test
- [ ] #2 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->
