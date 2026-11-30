---
id: TASK-78
title: 'Session step 3: one function from a unit to its components'' actions'
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T13:22:06Z'
labels:
  - session
dependencies: []
type: enhancement
ordinal: 146000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
One caller makes a component's actions, `Latti.Export.inLibraryGraph`, from the unit record. The session (TASK-80) needs the same list, and so does a unit's analysis as a planning task (TASK-59), which is made of this function, whichever lands first.

Factor out of `Latti.Export.inLibraryGraph` the function from a concrete in-library unit, its providers and its programs to the unit's setting (`Latti.Analysis.Setting`, with the configure action's `.buildinfo` joined to the components' fields for a Configure unit) and, per component in build order, the component as the unit holds it and as it is linked (`Target`), its inventory and its actions. The `LocalBuildInfo` it projects on the way stays inside it, for Cabal's Backpack configure and the registration records. The export, and through it the build, and the session call it. A refactor.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 One function takes a concrete in-library unit, its providers and its programs to the unit's setting and, per component in build order, the component as held and as linked, its inventory and its actions
- [ ] #2 For a Configure unit the setting's components have the configure action's `.buildinfo` joined
- [ ] #3 `Latti.Export.inLibraryGraph` calls it
- [ ] #4 The export of this repository and of every fixture is unchanged
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
