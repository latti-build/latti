---
id: TASK-98
title: Decide the per-project files and what latti clean does
status: To Do
assignee: []
created_date: '2026-11-24T07:59:31Z'
labels:
  - environment
  - cli
dependencies: []
type: spike
ordinal: 170000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
There is no per-project build directory, and environments are store outputs collected by age, yet session unit files and the Ninja export's default output need a place, and `latti clean` needs a meaning: probably to drop this project's roots and leases, so that collection may take its environments (`DESIGN.md` §9, §13). Also how a running `latti run`'s lease on its environment is represented.

Two-way: cache locations and a command's effect can change between releases. It settles with the store (§9).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §9 says where a project's own files live (session unit files, the Ninja export's default output) and how a lease is represented
- [ ] #2 `DESIGN.md` §13 says what `latti clean` removes
- [ ] #3 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->
