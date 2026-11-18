---
id: TASK-26
title: 'dependencies: and --with packages in the environment, and the lease'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - environment
  - project
milestone: m-2
dependencies:
  - TASK-22
type: feature
ordinal: 107000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
What M2 adds to environments as store outputs (TASK-22; `DESIGN.md` §9, §13): `latti run ghci` sees the environment, with the project file's `dependencies:` and the `--with` packages exposed and their executables on the PATH, one environment per invocation shape; the lease that keeps an environment from collection while a command runs; the Windows library path. `Latti.ProjectFile` does not read `dependencies:` yet (`DESIGN.md` §4).

Open beside it: how a running `latti run`'s lease on its environment is represented (`DESIGN.md` §16, item 7), and whether `dependencies:` shadows in the setup and tool namespaces (§16, item 15).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The project file's `dependencies:` are read, and exposed in the environment with their executables on the PATH
- [ ] #2 `--with` packages are exposed the same way, in an environment of their own shape
- [ ] #3 A lease keeps an environment from collection while a command runs
- [ ] #4 On Windows a program run through `latti run` finds its dynamic libraries
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
