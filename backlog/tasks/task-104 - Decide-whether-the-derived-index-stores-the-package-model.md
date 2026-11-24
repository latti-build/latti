---
id: TASK-104
title: Decide whether the derived index stores the package model
status: To Do
assignee: []
created_date: '2026-11-24T07:59:34Z'
labels:
  - sources
  - planning
dependencies: []
type: spike
ordinal: 176000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The derived index holds the solver's form of every revision, and a run with a lock parses the `.cabal` file of each pinned revision again to build its package model (`DESIGN.md` §2, §5, §7). A revision never changes, so its model could be stored once, keyed by its tar block like the solver's form.

Options: one stored form, the model, with the solver's form a projection of it; the model beside the solver's form; or neither, and parse every run.

Two-way: the derived index is a cache made from the index, and no format a user sees depends on it. It settles by measuring what parsing costs inside `latti plan` against the no-op target (§8).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 What parsing the pinned revisions costs inside a no-op `latti plan` is measured, and the number is in the notes
- [ ] #2 `DESIGN.md` §7 says what the derived index stores of a revision
- [ ] #3 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->
