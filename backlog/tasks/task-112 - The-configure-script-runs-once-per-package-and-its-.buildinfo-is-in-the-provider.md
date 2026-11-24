---
id: TASK-112
title: >-
  The configure script runs once per package, and its .buildinfo is in the
  provider
status: To Do
assignee: []
created_date: '2026-11-24T08:12:39Z'
labels:
  - graph-constructor
  - setup
dependencies: []
type: enhancement
ordinal: 184000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §3 runs a Configure package's script once per package, with the include and library directories of the dependency closure taken from the providers, and the provider of a Configure unit carries the `.buildinfo` as an artifact (§8), which its register node reads.

`latti` runs the script per unit, in the build directory of the main library and of each executable, as cabal-install does, and also while the graph is made, so that what the `.buildinfo` adds is in the actions and in the record. The script is given what Cabal's `runConfigureScript` gives it and not the closure's directories, and dependents see the `.buildinfo` only through the registered record (`latti/README.md`, "Is it the design?"). The script running while the graph is made is what keeps a Configure unit outside the planning tasks (TASK-59); which files the script writes is TASK-46.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The configure action runs once per package, and the main library and the executables read its `.buildinfo`
- [ ] #2 The script is given the include and library directories of the dependency closure
- [ ] #3 The script does not run while the graph is made: the provider of a Configure unit carries the `.buildinfo` as an artifact, and the register node reads it
- [ ] #4 The `configure` fixture and `network` build, and the committed exports are rewritten in the same commit
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
