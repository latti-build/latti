---
id: TASK-143
title: >-
  `Setup.hs` and `SetupHooks.hs` load in the editor, and a file latti has no
  flags for says why
status: To Do
assignee: []
created_date: '2026-11-30T09:05:10Z'
updated_date: '2026-11-30T09:12:04Z'
labels:
  - session
dependencies:
  - TASK-81
type: feature
ordinal: 150200
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Some files of a project are in no home unit, and the editor asks about them all the same.

- The `Setup.hs` of a Custom package and the `SetupHooks.hs` of a Hooks one are code latti compiles, into the package's Setup executable, against the setup dependencies. Someone editing one wants it typechecked with those flags.
- The components of a Custom or Hooks package build through that Setup executable, so latti has no flags for their files.
- The `Setup.hs` of a Simple or Configure package is not used at all: there is no `Cabal` in its plan to compile it against (`DESIGN.md` §3, §13).

`latti ide hie-bios` (TASK-81) gives each of these the session, which contains none of them, and what the editor then shows is misleading.

What exists. The Setup executable's compile is an edge of `Latti.Export.setupGraph` (`latti/src/Latti/Export.hs`): the setup macros header is written, then one `ghc` runs over the copy of `Setup.hs` the build makes (for a Hooks package, a generated `Setup.hs` beside `SetupHooks.hs`), with the packages of the setup closure. The answer names the package's own file, not that copy. The session has its home units and their unit files, not the unit a file belongs to; the inventory of each home component (`Latti.Analysis.Sources.inventory`) has its source files.

A file that no component contains at all, a script for one, is not decided here: what the editor does with it is one of the session's open points (TASK-75).

Depends on TASK-81: the helper, whose answer for these files this changes.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The `Setup.hs` of a Custom package and the `SetupHooks.hs` of a Hooks one get the Setup executable's compile options, interactive, with the setup closure built and the setup macros header written, naming the package's own file
- [ ] #2 A file of a Custom or Hooks package's components gets an error saying latti builds that package through its Setup and cannot give its flags
- [ ] #3 The `Setup.hs` of a Simple or Configure package gets an error saying latti does not use it
- [ ] #4 `custom` and `hooks`: `ghc -fno-code` with the answer typechecks `Setup.hs` and `SetupHooks.hs`, and a file of the package's library gets the error
- [ ] #5 The session has, for each source file of a home component, the unit it belongs to; any other file still gets the session
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
