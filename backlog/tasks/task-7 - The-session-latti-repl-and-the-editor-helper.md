---
id: TASK-7
title: The session, latti repl and the editor helper
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - cli
dependencies: []
type: task
ordinal: 94000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A draft. Open in `DESIGN.md` §13, after the experiments recorded there: a multiple-home-unit session made from the plan, with `latti repl` and `latti ide hie-bios` as its two consumers. The prototype's inherited code stays as it is where the session can use it; everything new is `Latti.*`. A subtask that adds modules to `latti.cabal` rewrites the bootstrap export in the same commit, since the module list is in the plan. Nothing changes what `latti build` produces, except TASK-7.2, which makes it wait for another latti on the same project.

It holds nothing up, and meets planning in the engine (TASK-2) in two places. TASK-7.4's function is the one "A unit's analysis as a planning task" (TASK-2.7) is made of, whichever lands first. TASK-7.6's unit files are rendered from the compile step's `GhcOptions`, and from Lattice's own configured unit once TASK-2.1 has landed (`DESIGN.md` §8, §13).

What exists. The compile of a component is data: the `Compile` step of `Latti.Action` holds its command, rendered from the `GhcOptions` of `Latti.Analysis.GhcStep.GhcStep`, made by `Latti.Analysis.Component.componentActions` from the unit's options (`Latti.Analysis.UnitOptions.unitOptions`), its projected `LocalBuildInfo` (`Latti.Provider.localBuildInfo`) and the inventory of its sources (`Latti.Analysis.Sources.inventory`). One caller makes that list, `Latti.Export.inLibraryGraph`, from the unit record; `latti build` runs the graph the export makes. The inherited `GhcOptions` has `ghcOptUnitFiles` (`-unit @file`) and the Backpack fields, and lacks `-working-dir`, `-this-package-name`, `-hidden-module` and `-reexported-module`. `Latti.Run` has the spawn, the exit status and the environment file a fallback needs. Two latti processes on one project are not serialised: nothing locks `.latti/`.

After M0. The session is a consumer of the plan and the actions, so M0 changes its internals and not its interface: once the engine schedules modules, "every action before the compile" becomes "every action the home units' module compiles depend on", and the unit files stay as they are.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 With the user's agreement, `DESIGN.md` §13 marks the session, `latti repl` and `latti ide hie-bios` implemented
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 Every subtask is done or archived
<!-- DOD:END -->
