---
id: TASK-98
title: >-
  What does a project keep outside the store, and what does `latti clean`
  remove?
status: To Do
assignee: []
created_date: '2026-11-24T07:59:31Z'
updated_date: '2026-11-30T09:10:30Z'
labels:
  - environment
  - cli
dependencies: []
priority: low
type: spike
ordinal: 170000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §9 has no per-project build directory, and environments are store outputs collected by age. A few things are still a project's own and have no place:

- session unit files (§13), and the Ninja export's default output;
- perhaps a short path to the project's executables, as cargo copies them up to `target/debug/` (`latti/README.md` leaves it open with this spike);
- the lease a running `latti run` holds on its environment against collection (§9, §13), whose representation is not chosen;
- a meaning for `latti clean` (§13): probably to drop this project's roots and leases, so that collection may take its environments. §9 also has an explicit `latti cache clean` for the store, and nothing says whether the two are one command.

Blocked on the answer: the lease of a running `latti run` cannot be built until its representation is chosen. The session's unit files go under the project's `.latti/` until a location is.

Options. For the location: a directory inside the project, ignored by version control; or a directory under the user's cache directory, named by the project root. For the lease: a lock held on a file for the life of the process; or a file naming the process, which collection checks. For `latti clean`: drop the project's roots and leases and let collection by age do the rest; or remove what only this project reaches at once.

Two-way: cache locations and a command's effect can change between releases. It settles with the store's roots and collection (§9), when outputs leave the project's `.latti/`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §9 says where a project's own files live (session unit files, the Ninja export's default output), and whether its executables are copied or linked somewhere shorter
- [ ] #2 `DESIGN.md` §9 says how a lease is represented
- [ ] #3 `DESIGN.md` §13 says what `latti clean` removes, and how it relates to `latti cache clean`
- [ ] #4 Tasks are created for what the answer makes possible
<!-- AC:END -->
