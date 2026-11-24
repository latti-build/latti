---
id: TASK-95
title: Decide whether installed packages are part of the lock
status: To Do
assignee: []
created_date: '2026-11-24T07:59:30Z'
labels:
  - solver
dependencies: []
type: spike
ordinal: 167000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
An installed choice is not a lock entry, on the assumption that the compiler id implies the global db's contents (`DESIGN.md` §5). A global db with packages installed by hand, or a distribution's GHC, resolves differently from the same lock, which breaks "`--locked` is reproducible".

Options: record installed choices (name, version, ABI hash) as entries with an `installed` source; or restrict "installed" to the packages the compiler ships, and treat anything else in the global db as invisible.

One-way: it is lock format version 3, and the reproducibility promise is what users commit to. It settles before the lock has users outside this repository.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §5 says whether an installed choice is a lock entry, or which installed packages resolution sees
- [ ] #2 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->
