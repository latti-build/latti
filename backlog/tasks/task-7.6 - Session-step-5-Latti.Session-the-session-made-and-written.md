---
id: TASK-7.6
title: 'Session step 5: Latti.Session, the session made and written'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels: []
dependencies:
  - TASK-7.1
  - TASK-7.3
  - TASK-7.4
  - TASK-7.5
parent_task_id: TASK-7
type: feature
ordinal: 96000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
From the plan and the home units (TASK-7.5):

1. *Build what is not home.* The direct non-home dependencies of the home units, libraries and `build-tool-depends` executables, are the targets of `buildSelected`, unchanged: by the closure rule their closure contains no home unit. A unit from a repository that is home has its sources fetched and unpacked (`Latti.Build.ensureSources`).
2. *Prepare each home unit.* Step 3's function (TASK-7.4), then every action before the component's `Compile` (autogen, preprocessing, the `.hs-boot` copies), run through `latti-engine` as `latti build` runs them, and the extra sources as step 0 (TASK-7.1) found they must be. Nothing is compiled. Every step is the build's own action, so the rebuilder that skips a preprocessed module that is up to date applies.
3. *The unit file.* The `Compile` step's `GhcOptions` (the `GhcStep`'s, before it is rendered) with the mode, the output directories, the way and its suffixes, the optimisation level, the job count and the verbosity removed; `-working-dir` the unit's package directory; `-this-package-name` the package name the unit's provider registers (for a sublibrary, as its record names it, which step 0 or a fixture settles); `-hidden-module` for each module a library does not expose, `other-modules` and autogen modules among them, and `-reexported-module` for each reexport (TASK-7.3); the package-db stack without any home unit's own db. Rendered, escaped, and written to `.latti/cache/session/` under its digest, so an unchanged session is the same files.
4. *The checks.* One way for the session: the interpreter's, with the dependencies built in it (step 0's last question).

The result, `Session`, is the home units, in order, with their unit files, and for each source file of a home component, the unit it belongs to. `latti plan` gains nothing: the session is not an action graph.

The unit files are rendered from the compile step's `GhcOptions`, and from Lattice's own configured unit once TASK-2.1 has landed.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The direct non-home dependencies of the home units are built by `buildSelected`, unchanged; a home unit from a repository has its sources fetched and unpacked
- [ ] #2 Each home unit is prepared: every action before its components' `Compile` runs through `latti-engine` as `latti build` runs it, and nothing is compiled
- [ ] #3 A unit file per home unit is rendered, escaped and written to `.latti/cache/session/` under its digest; an unchanged session is the same files
- [ ] #4 The session has one way, the interpreter's, with the dependencies built in it
- [ ] #5 `Session` is the home units, in order, with their unit files, and for each source file of a home component the unit it belongs to
- [ ] #6 `latti plan` is unchanged
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
