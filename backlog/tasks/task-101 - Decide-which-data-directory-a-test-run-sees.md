---
id: TASK-101
title: Decide which data directory a test run sees
status: Done
assignee: []
created_date: '2026-11-24T07:59:32Z'
updated_date: '2026-11-30T09:25:03Z'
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
- [x] #1 `DESIGN.md` §13 says which data directory `latti test` and `latti run pkg:test:foo` give a test
- [x] #2 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Decided: a test suite sees the unit's copied `data/`, whether `latti test` runs it or `latti run pkg:test:NAME` does; a command that is not a test suite keeps the package's source directory. `DESIGN.md` §13 (`latti run`, *Variables*) states it with the reason (a test reads what a dependent of the package would, so a file missing from `data-files` fails the test and not the sdist) and the alternative rejected; §8's *test* action names the copied `data/`.

`latti` already gives a test the copied `data/`. Where it departs is `latti run` of any other command, which gets the copy too: TASK-146, cited from `latti/README.md`.
<!-- SECTION:FINAL_SUMMARY:END -->
