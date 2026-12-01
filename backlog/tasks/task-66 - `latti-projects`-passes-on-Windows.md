---
id: TASK-66
title: '`latti-projects` passes on Windows'
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-01T14:32:14Z'
labels:
  - windows-export
  - windows
  - repo-ci
milestone: m-5
dependencies: []
type: chore
ordinal: 134000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-projects` has not run on Windows. It is the one end-to-end check of a build by `latti`: for each fixture, `latti build` from an empty build directory and a second run that is up to date, then the Ninja export built and tested with `ninja` (`latti/test/projects/README.md`). On Windows only latti's own export has been built, by hand (`DESIGN.md` §13, "The Windows rendering"), so nothing there checks `latti build` on a fixture, nor the rendering of a Setup-mode unit, a Hooks unit, a preprocessor's data directory or a test run. Windows is tier 1 (`DESIGN.md` §14), and CI's Windows job builds and tests with cabal only.

Each fixture writes its own `latti.lock` on its first build, so the suite needs no lock that covers Windows. It needs a Windows machine with GHC, `ninja`, network access and an MSYS `sh`, for the `configure` fixture and the export's generated scripts. A failure too large to fix here is a `bug` task of its own.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 On Windows, `latti-projects` passes: every buildable fixture builds with `latti build`, a second run is up to date, and its export builds and tests with `ninja`
- [ ] #2 CI runs `latti-projects` on Windows
- [ ] #3 `DESIGN.md` §13 and `latti/README.md` do not list the fixtures on Windows among what is not checked
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
