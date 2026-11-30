---
id: TASK-67
title: '`latti build` builds this repository on Windows'
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:19:06Z'
labels:
  - windows-export
  - windows
  - engine
milestone: m-5
dependencies: []
type: feature
ordinal: 135000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti build`, the engine's own run of the action graph, has never run on Windows. What has been checked there is the Ninja export of latti itself, built by hand with `ninja` (`DESIGN.md` §13), which runs the same commands through another executor: the engine's spawning of processes, its response files, its traces and file stamps, the in-process conversion of a module graph's makefile and the reading of interface dumps have not run on the platform. Windows is tier 1 (`DESIGN.md` §14), and a user there has no `latti build` known to work.

This repository is the project: about a hundred units, with `network`'s configure script, which needs an MSYS `sh`, `hsc2hs` and `alex`. `latti.lock` covers `x86_64-linux` alone, so on Windows the build solves around it, and the lock it writes is the machine's and is not committed until one lock covers both platforms (TASK-29). The fixtures on Windows are `latti-projects`' (TASK-66).

It needs a Windows machine with GHC and an MSYS `sh`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 On Windows, `latti build` builds every workspace component of this repository, and the `latti` it builds runs
- [ ] #2 A second `latti build` there runs no action
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
