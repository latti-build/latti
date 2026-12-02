---
id: TASK-95
title: >-
  Is an installed choice a lock entry, or which installed packages does
  resolution see?
status: To Do
assignee: []
created_date: '2026-11-24T07:59:30Z'
updated_date: '2026-12-02T06:05:03Z'
labels:
  - solver
milestone: m-12
dependencies: []
priority: high
type: spike
ordinal: 167000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §5 makes the compiler's whole global package db visible to resolution and records no installed choice in the lock, on the assumption that the compiler id in the lock's header implies the global db's contents. A global db with packages installed by hand, or a distribution's GHC, resolves differently from the same lock. That breaks the promise that `--locked` is reproducible and that a locked project builds identically on a second machine, which is what a team committing `latti.lock` relies on.

Blocked on it: one lock for every declared platform (TASK-29), which resolves for platforms other than the machine's and has to know what each takes as installed. The answer changes what the lock's reader and writer hold (`Latti.Lock`, `Latti.LockedPlan`) and which installed packages `Latti.Solve` is given.

Options: record installed choices (name, version, ABI hash) as entries with an `installed` source; or restrict "installed" to the packages the compiler ships, and treat anything else in the global db as invisible.

One-way: recording them is lock format version 3 (the format is version 2), and the reproducibility promise is what users commit to. It settles before the lock has users outside this repository.

`DESIGN.md` names this spike in two places: §5, "The solver", and the "How to read it" paragraph at the top, which uses it as the example of a spike's citation. Closing it changes both.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §5 says whether an installed choice is a lock entry, or which installed packages resolution sees
- [ ] #2 Tasks are created for what the answer makes possible
<!-- AC:END -->
