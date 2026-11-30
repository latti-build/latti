---
id: TASK-23
title: 'M1 done: latti-parsing builds and passes its golden suite under latti'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:13:30Z'
labels: []
dependencies: []
type: chore
ordinal: 72000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
M1, one local package, proves the target graph and the native build of a `Simple` package.

Scope. A project with one `.cabal` package whose dependencies are all GHC boot libraries. Configured units from the description with conditionals resolved; the library compiled and its package database entry written into the environment (TASK-21, TASK-22); the executable linked; the test suite built and run (`DESIGN.md` §6). `latti build`, `latti test`, `latti run EXE`, building only the executable's closure into its own environment in the store, and `latti run ghci` against the workspace library and the boot libraries (`DESIGN.md` §9, §13).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti-parsing` builds and its golden suite passes under `latti`, with no `cabal` involved
- [ ] #2 It holds on Windows too, in CI
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Not done. Archived: it held the milestone and had no work of its own. `latti` builds this repository with no cabal and the `latti-parsing` suite passes in the export's `ninja test` (`latti/README.md`, "What has been checked"); a build by `latti` on Windows is TASK-66 and TASK-67.
<!-- SECTION:NOTES:END -->
