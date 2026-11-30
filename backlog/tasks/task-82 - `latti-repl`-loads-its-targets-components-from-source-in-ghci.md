---
id: TASK-82
title: '`latti repl` loads its targets'' components from source in ghci'
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:11:38Z'
labels:
  - session
  - cli
dependencies:
  - TASK-81
type: feature
ordinal: 150000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti run ghci` is ghci over built packages: the project as its users see it, with no component's flags, no access to `other-modules`, and no `:reload` of workspace code (`DESIGN.md` §13). Someone working on a component needs ghci on its source, with the flags the build compiles it with. `latti repl [TARGET...]` builds what the session of its targets needs and runs `ghc --interactive` with a `-unit @file` per home unit. It is the session `latti ide hie-bios` makes (TASK-81), for the targets' components in place of every component, so the editor and the repl cannot disagree about flags. A new command, following the `cli-guidelines` skill.

What GHC does (GHC 9.12.2; `DESIGN.md` §13):

- GHCi makes the last `-unit` the active one. The prompt sees the active unit's own modules only; `import`, evaluation, `:type` and `:reload` work, and `:load` and `:module` are refused in multi-mode.
- A session with a unit that instantiates an indefinite one typechecks with `-fno-code` and fails with object code or bytecode (`unknown unit`). That is why the repl refuses such a session while the editor helper need not.
- Every unit of a session must be compiled the same way: a unit given `-prof` or `-dynamic` makes the other units fail, reading `base`'s interfaces of the wrong way. A plan has one profile, so the session checks this rather than arranging it.

The interpreter loads the code of the units that are not home in the way GHC itself is linked. On a dynamic GHC the inherited planner builds shared libraries by default (`needsSharedLib` in `Distribution.Client.ProjectPlanning`), each library compiled `-static -dynamic-too`. That ghci loads them as built is not measured; the `with-split` fixture shows it, since its library calls `split`'s `splitOn`.

What exists. `Latti.Run.runRun` resolves `latti run`'s program, builds with `Latti.Orchestration.buildSelected`, and spawns inline with `delegate_ctlc`, exiting with the child's status, or 128+N when signal N killed it. `Latti.Targets` parses targets as `build` takes them.

Depends on TASK-81: the home units and the unit files.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti repl [TARGET...]` takes targets as `build` takes them; with none, the package in the current directory, its library first
- [ ] #2 It builds the session for those components and runs `ghc --interactive` with the unit files, the first target's unit last
- [ ] #3 An instantiation of an indefinite unit is refused, naming it: `latti repl` on the `backpack` fixture's executable refuses
- [ ] #4 The spawn, the Ctrl-C handling and the exit status are `latti run`'s, in one function both use
- [ ] #5 `with-split`: `latti repl` with a script on standard input evaluates a library function and exits with ghci's status
- [ ] #6 The session has one way, the interpreter's: a unit that is not home and was not built in that way is reported, naming it, before ghci starts
- [ ] #7 `latti/README.md` lists the command and where it departs from `DESIGN.md`
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
