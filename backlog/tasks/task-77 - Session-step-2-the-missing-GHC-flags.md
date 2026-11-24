---
id: TASK-77
title: 'Session step 2: the missing GHC flags'
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T13:22:05Z'
labels:
  - session
dependencies: []
type: enhancement
ordinal: 145000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`Latti.Analysis.Ghc` renders a component's command from the unit, the Backpack arguments among them, and has no `-unit @file`, `-working-dir`, `-this-package-name`, `-hidden-module` or `-reexported-module`, which a session's unit files need (TASK-80). The inherited `GhcOptions`, which had `-unit @file`, is gone with its renderer (TASK-53).

A unit file is a response file, so its arguments go through the response-file escaping of `Latti.ResponseFile` (`escapeResponseFileArg`); every Windows home directory with a full name has a space in it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `Latti.Analysis.Ghc` renders `-unit @file`, `-working-dir`, `-this-package-name`, `-hidden-module` and `-reexported-module`, for GHC 9.4 and later
- [ ] #2 A test in `cabal test` renders each and checks the arguments
- [ ] #3 A test escapes a unit file's argument that is a path with a space
- [ ] #4 No action's command has the new arguments: the exports are unchanged
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
