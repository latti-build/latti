---
id: TASK-7.7
title: 'Session step 6: latti ide hie-bios'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T08:47:00Z'
labels:
  - cli
dependencies:
  - TASK-7.1
  - TASK-7.2
  - TASK-7.6
parent_task_id: TASK-7
type: feature
ordinal: 44000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti ide hie-bios [FILE]`: a new command group, `ide`, with one command, following the `cli-guidelines` skill and `DESIGN.md` §13.

The file is `HIE_BIOS_ARG`, else the argument; the arguments go to `HIE_BIOS_OUTPUT`, else to standard output; the dependencies (every project `.cabal` file, `cabal.project`, `latti.lock`) go to `HIE_BIOS_DEPS` when it is set, written before planning, so that a `.cabal` file that fails to parse is still watched; they are the inputs of planning's first two stages (TASK-2), and come from there once those are tasks. Messages go to standard error, which HLS logs. The lock is written as `build` writes it, so a second call finds it unchanged and HLS does not reload for it.

The answer by file:

- in a home unit: the session (TASK-7.6), `-unit @file` per home unit;
- the `Setup.hs` of a Custom package, or the `SetupHooks.hs` of a Hooks one, in the project: the Setup executable's compile options (`setupCompileOptions`), interactive, with the setup closure built and the setup macros header written, naming the package's own file rather than the copy the build compiles;
- a file of a Custom or Hooks package's components: an error saying latti builds that package through its Setup and cannot give its flags;
- the `Setup.hs` of a Simple or Configure package: an error saying latti does not use it;
- any other file: what step 0 (TASK-7.1) found. Either the session, or the `latti run ghci` environment as flags (the environment file's dbs and `-package-id`s), with the file as the target.

With GHC before 9.4 the answer is the owning component's flags alone. `latti ide init`, which would write the `hie.yaml`, waits until the two lines prove too few.

An editor runs the helper while the user runs `latti build`, which is what the lock is for (TASK-7.2).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti ide hie-bios [FILE]` takes the file from `HIE_BIOS_ARG`, else the argument, and writes the arguments to `HIE_BIOS_OUTPUT`, else to standard output; messages go to standard error
- [ ] #2 The dependencies (every project `.cabal` file, `cabal.project`, `latti.lock`) go to `HIE_BIOS_DEPS` when it is set, written before planning, so that a `.cabal` file that fails to parse is still watched
- [ ] #3 A file in a home unit gets the session: `-unit @file` per home unit
- [ ] #4 The `Setup.hs` of a Custom package and the `SetupHooks.hs` of a Hooks one get the Setup executable's compile options, interactive, naming the package's own file
- [ ] #5 A file of a Custom or Hooks package's components, and the `Setup.hs` of a Simple or Configure package, each get an error that says why
- [ ] #6 Any other file gets what step 0 found
- [ ] #7 With GHC before 9.4 the answer is the owning component's flags alone
- [ ] #8 A second call finds the lock unchanged
- [ ] #9 The repository's `README.md` has the `hie.yaml`, and the `with-ghc:` line a project with `with-compiler:` needs
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
