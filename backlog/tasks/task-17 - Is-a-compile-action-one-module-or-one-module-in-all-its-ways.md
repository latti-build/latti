---
id: TASK-17
title: Is a compile action one module, or one module in all its ways?
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:12:30Z'
labels:
  - engine
milestone: m-5
dependencies:
  - TASK-15
type: spike
ordinal: 66000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
One GHC invocation writes a module's `.hi` and `.o` together, and with `-dynamic-too` their dynamic twins as well; `latti` compiles a pair of ways in one invocation where the compiler supports it (`latti/src/Latti/Analysis/Compile.hs`). `DESIGN.md` §11 keys the action, maps each output to its one producer, and leaves undecided whether the unit of a compile action is one module or one module in all its ways. One action for all the ways starts GHC once per module and shares the front end's work; one action per way lets a build that needs one way skip the others, and makes the store's entries finer.

What is blocked: the granularity of a compile's entry in the store (`DESIGN.md` §9), which fixes what two builds that want different ways can share. It cannot be answered without measuring both shapes on a real build with a compile per module.

Two-way: the store is a cache, and its format can change with a version bump.

Depends on TASK-15: both shapes are measured on the build that compiles one module per action.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 What an action with several outputs looks like in the engine and in the Ninja export, when GHC writes `.hi`, `.o` and their dynamic twins together, is shown on the per-module build and described in the notes
- [ ] #2 The cost of one action per module and way against one per module in all its ways is measured on this repository, for a cold build and for a build after an edit, and the numbers are in the notes
- [ ] #3 `DESIGN.md` §11 states the unit of a compile action, in place of the line that leaves it undecided
- [ ] #4 Tasks are created for what the answer makes possible
<!-- AC:END -->
