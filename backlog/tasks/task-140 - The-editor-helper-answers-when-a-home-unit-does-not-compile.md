---
id: TASK-140
title: The editor helper answers when a home unit does not compile
status: To Do
assignee: []
created_date: '2026-11-30T09:05:08Z'
updated_date: '2026-12-02T03:59:21Z'
labels:
  - session
milestone: m-11
dependencies:
  - TASK-81
type: enhancement
ordinal: 149100
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
While code is being edited the tree usually does not compile, and that is when the editor asks for a session again: HLS runs the helper anew whenever a `.cabal` file, `cabal.project` or `latti.lock` changes. `latti ide hie-bios` (TASK-81) builds the home units with everything else before it answers, so a type error in a workspace package leaves the editor with no session.

The design builds what is not home and nothing of what is (`DESIGN.md` §13, "Build what is not home, and nothing of what is"): of each home unit, only the actions its compile depends on run, which are autogen, preprocessing with the build tools it needs, the `.hs-boot` copies and a Configure unit's script. In the action graph these are the nodes the home units' compile nodes depend on, less the other home units' nodes. Each is the build's own action, run through `latti-engine`, so the rebuilder that skips a preprocessed module that is up to date applies.

What exists. A component's actions are a list of `Latti.Action` steps in the order the export makes their nodes (`Latti.Analysis.Component.componentActions`); `Compile` is the step the session stops before. A Configure unit's script runs while the graph is made (`latti/README.md`), and the `.buildinfo` it writes is joined to the components' fields in the unit's setting, which the unit files are rendered from.

C sources of a home unit are not compiled here. Whether their objects are part of what a session needs, and how they reach GHC, is one of the session's open points (TASK-75).

Depends on TASK-81: the helper, its home units and its unit files; every criterion is the helper's behaviour.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Of each home unit, every action before its components' `Compile` (autogen, preprocessing, the `.hs-boot` copies, a Configure unit's script) runs through `latti-engine` as `latti build` runs it, and no module of a home unit is compiled
- [ ] #2 `with-split` with a type error in the library: `latti ide hie-bios` exits zero and gives the session it gives without the error
- [ ] #3 `configure`: the session sees what the `.buildinfo` adds
- [ ] #4 A second call runs no action
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
