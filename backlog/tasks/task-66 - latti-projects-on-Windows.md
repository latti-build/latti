---
id: TASK-66
title: latti-projects on Windows
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:46Z'
labels:
  - windows-export
  - windows
  - repo-ci
dependencies: []
type: chore
ordinal: 134000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-projects` has not run on Windows: the Windows rendering of the Ninja export is checked by hand, for latti's own export only. Every fixture exported, built and tested with `ninja` there is what checks the rendering of a Setup-mode unit, a Hooks unit, a preprocessor's data directory and a test run.

Needs a Windows machine with GHC, `ninja` and an MSYS `sh`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 On Windows, `latti-projects` exports, builds and tests every fixture with `ninja`
- [ ] #2 CI runs it on Windows
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
