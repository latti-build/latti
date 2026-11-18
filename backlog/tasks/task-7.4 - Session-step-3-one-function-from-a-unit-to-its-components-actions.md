---
id: TASK-7.4
title: 'Session step 3: one function from a unit to its components'' actions'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels: []
dependencies: []
parent_task_id: TASK-7
type: enhancement
ordinal: 41000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
One caller makes a component's actions, `Latti.Export.inLibraryGraph`, from the unit record. The session (TASK-7.6) needs the same list, and so does a unit's analysis as a planning task (TASK-2.7), which is made of this function, whichever lands first.

Factor out of `Latti.Export.inLibraryGraph` the function from a concrete in-library unit, its providers and its programs to the `LocalBuildInfo` (with the configure action's `.buildinfo` merged for a Configure unit) and the unit's options, and per component, in build order, its `TargetInfo`, inventory and actions. The export, and through it the build, and the session call it. A refactor.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 One function takes a concrete in-library unit, its providers and its programs to the `LocalBuildInfo`, the unit's options and, per component in build order, its `TargetInfo`, inventory and actions
- [ ] #2 For a Configure unit the `LocalBuildInfo` has the configure action's `.buildinfo` merged
- [ ] #3 `Latti.Export.inLibraryGraph` calls it
- [ ] #4 The export of this repository and of every fixture is unchanged
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
