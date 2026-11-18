---
id: TASK-7.3
title: 'Session step 2: the missing GHC flags'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels: []
dependencies: []
parent_task_id: TASK-7
type: enhancement
ordinal: 40000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The inherited `GhcOptions` has `ghcOptUnitFiles` (`-unit @file`) and the Backpack fields, and lacks `-working-dir`, `-this-package-name`, `-hidden-module` and `-reexported-module`, which a session's unit files need (TASK-7.6). Nothing sets them yet.

A unit file is a response file, so its arguments go through the response-file escaping of `Latti.ResponseFile` (`escapeResponseFileArg`); every Windows home directory with a full name has a space in it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `GhcOptions` has `ghcOptWorkingDir`, `ghcOptThisPackageName`, `ghcOptHiddenModules` and `ghcOptReexportedModules`, rendered by `ghcArgs` for GHC 9.4 and later
- [ ] #2 A test in `cabal test` renders each and checks the arguments
- [ ] #3 A test escapes a unit file's argument that is a path with a space
- [ ] #4 Nothing sets the new fields: the exports are unchanged
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
