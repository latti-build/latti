---
id: TASK-112
title: The configure script runs once per package, with the closure's directories
status: To Do
assignee: []
created_date: '2026-11-24T08:12:39Z'
updated_date: '2026-11-30T09:14:17Z'
labels:
  - graph-constructor
  - setup
dependencies: []
type: enhancement
ordinal: 184000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §3 runs a Configure package's script once per package, not once per component, with the include and library directories of the dependency closure taken from the providers. `latti` runs it per unit, in the build directory of the main library and of each executable, as cabal-install does, and gives it what Cabal's `runConfigureScript` gives it, the C compiler and its flags, the flag assignment and `extra-prog-path`, and not the closure's directories (`latti/README.md`, "Is it the design?"). A package with a library and two executables runs its script three times, and a script that looks for a header of a dependency finds it only where the system has it.

The script also runs while the graph is made, so that what its `.buildinfo` adds is in the actions and in the record; that stays as it is here. How the actions take the `.buildinfo` when the script runs only as an action is undecided (TASK-136). Which files the script writes beside the `.buildinfo` is TASK-46.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The plan of a Configure package has one configure action, in a directory of the package's and of no one unit, and the main library and each executable read its `.buildinfo`
- [ ] #2 The script is given the include and library directories of the dependency closure, from the providers
- [ ] #3 The `configure` fixture and `network` build, and the committed exports are rewritten in the same commit
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
