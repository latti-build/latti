---
id: TASK-96
title: When are the programs that analysis needs built and run?
status: Done
assignee: []
created_date: '2026-11-24T07:59:30Z'
updated_date: '2026-11-30T14:20:45Z'
labels:
  - planning
  - setup
dependencies: []
priority: high
type: spike
ordinal: 59000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A Hooks unit's pre-configure hook and rules, and a test suite's `test-code-generators`, produce nodes, so they run before the graph exists; but running them means building them first, which the rule that analysis is a pure function of plan and providers does not cover (`DESIGN.md` §8, "Programs that run before the graph exists"; §3; §11, "Planning tasks").

Blocked on the answer:
- The engine's keys. A planning task that fetches an action's output needs an action's key and a planning key (`Latti.Engine.Task`) to be one key space, behind one scheduler and one store; two layers that share only the trace database cannot do it. A task for the engine's keys is created from the answer.
- A unit's analysis kept between runs (TASK-59), which leaves a Configure unit outside its tasks until this is answered.
- The `latti-hooks` protocol (TASK-41), which fixes when each hook is called.
- `test-code-generators`, which the package model does not hold and `latti` does not run (`latti/README.md`, "Is it the design?").

Options: stage analysis, so that a unit whose analysis needs a program is analysed after that program's unit is built, the analysis being a planning task that fetches the program's output, which needs one key space; or make those programs actions whose outputs add edges to pre-declared nodes, through a discovery edge as the module graph does, which leaves planning and building as two layers. `DESIGN.md` §8 sketches the first.

One-way for the `latti-hooks` protocol, which is public; two-way for `test-code-generators` and for the engine's key types. The mechanism settles here; when each hook is called settles with TASK-41.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `DESIGN.md` §8 says when a program that analysis needs is built and run, for a Hooks unit's hooks and for `test-code-generators`
- [x] #2 `DESIGN.md` §11 says whether an action's key and a planning key are one key space
- [x] #3 Tasks are created for what the answer makes possible
<!-- AC:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Decided: no program runs before the graph exists. Analysis is a pure function of the plan and the providers for every unit. A program whose output shapes a unit's build (a configure script, a test suite's `code-generators`, a Hooks unit's hooks and pre-build rules) runs in an action of that unit, and the unit's other nodes take what it wrote as an input, a file or a response file of arguments. Where its output would name nodes, the component compiles as a dependency's does, one `ghc --make` per way, on a workspace package too. Under `latti-hooks` a component's pre-build rules run inside one node, by Cabal's executor in the shim, and are not Lattice's nodes. An action's key and a planning key are two key spaces, in two layers: planning feeds building through the build graph and is never fed by it. `latti-engine` changes in nothing, so no task for the engine's keys is created.

Where it is: `DESIGN.md` §8, "No program runs before the graph exists", with the alternatives not taken as *Rejected* entries (analysis in stages, analysis deferred to the build, planning again from what a build wrote, Hooks rules as nodes); §11, "Planning tasks" (*Planning feeds building, and is never fed by it*; *Rejected: one key space*); §10 for the two kinds of workspace component that compile with `ghc --make`; §3 for the `latti-hooks` sketch (rules stay inside the shim, no hook during analysis); §8's module list, build graph and action vocabulary follow. The field is `code-generators` throughout. `latti/README.md` cites what replaces this spike.

Left undecided, each named where the design has the hole: whether an in-library action may write a directory whose files no action declares, or the program runs in the node that compiles and links the component (TASK-157, created); which node calls which hook, and how a library's archive and the provider take what a diff adds (TASK-41); how a Configure unit's nodes take the `.buildinfo`, and what happens to a field that would add a node (TASK-136).

Created: the spike TASK-157, and a draft, "A test suite's code generators run as an action", which waits for it. Edited: TASK-136 (the option of an analysis that fetches the script's output dropped, a sample of four templates as evidence, the node-adding field added to what it settles), TASK-41 (what the protocol may assume, what is left), TASK-59 (the Configure unit waits for TASK-136 alone).

Evidence for the criteria: `rg -n 'TASK-96\b' DESIGN.md latti latti-engine latti-package CLAUDE.md` finds nothing; §8 and §11 hold the sentences above.
<!-- SECTION:FINAL_SUMMARY:END -->
