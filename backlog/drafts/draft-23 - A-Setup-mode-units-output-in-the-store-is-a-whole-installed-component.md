---
id: DRAFT-23
title: A Setup-mode unit's output in the store is a whole installed component
status: Draft
assignee: []
created_date: '2026-12-02T04:01:33Z'
updated_date: '2026-12-02T04:48:56Z'
labels:
  - setup
  - engine
dependencies: []
type: feature
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §9 has a Setup-mode unit as one coarse action per phase whose output is a whole installed component. `latti`'s Setup phases declare the `setup-config` file, a stamp and the registration record, and not the libraries, interfaces and executables a Setup writes (`setupGraph` in `latti/src/Latti/Export.hs`): a dependent reads them through the record, and an executable a Setup-mode unit installs is read undeclared (`latti/README.md`, "Where it departs"). So the store cannot restore a Setup-mode unit, which is built again when its outputs are gone (TASK-118), and a discovery file may name a path under its directory that no action declares (TASK-47).

Held for two reasons. Whether an action may write a directory whose files no action declares, and how the store keeps one, is undecided (TASK-157). And a Custom package's components becoming units of their own (TASK-36) changes which directories a phase writes. It is written as a task when TASK-157 is answered.
<!-- SECTION:DESCRIPTION:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
