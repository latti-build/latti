---
id: TASK-157
title: May an in-library action write a directory whose files no action declares?
status: To Do
assignee: []
created_date: '2026-11-30T14:16:49Z'
labels:
  - graph-constructor
dependencies: []
priority: low
type: spike
ordinal: 190500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A test suite's `code-generators` and, under `latti-hooks`, a Hooks unit's hooks and pre-build rules run in an action of their unit, and nothing they write makes a node: the component compiles as a dependency's does, one `ghc --make` per way, with the module names in a response file (`DESIGN.md` §8, "No program runs before the graph exists"; §10). That settles the nodes and leaves the files. A generator writes its modules into a target directory and prints their names, and a rule writes what its hooks executable says it writes, so which files there are is known only once the program ran. §8 has an analysis declare every output and bind it to one action, refuses a file under a directory of outputs that no action writes, and lets a discovery edge's file name only declared artifacts and sources; §9 names an action's outputs by its digest and brings them back from the store. None of them has a directory whose contents are not declared.

Blocked: running a test suite's code generators, which `latti` does not do (`latti/README.md`, "Is it the design?"), since the action that runs them cannot be written until its outputs can be; and, for the `latti-hooks` protocol (TASK-41), what the node that runs a component's rules declares.

Options. The program's action declares the directory as one output and its files not at all, as a Setup phase writes more than Lattice reads of it (§3), and the compile reads the directory whole: the store then keeps and restores a directory, and Ninja takes a directory as an edge's output. Or the program runs in the one node that compiles and links the component, whose declared outputs are the component's own (the executable): no undeclared file crosses an edge, and the program runs again whenever the component compiles. Or a directory is an artifact of its own kind, digested as a tree, which is Bazel's tree artifact.

Two-way: the engine's traces carry a version, and an export is written again by `latti plan`.

What settles it: what the store needs in order to restore an action's outputs (§9; TASK-118), whether Ninja rebuilds correctly from a directory output on Linux, macOS and Windows, and what the discovery edge of such a component may name.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §8 says how the graph holds files whose names are known only once the action that writes them ran: an in-library action may write a directory whose files no action declares, or the program runs in the node that compiles and links the component
- [ ] #2 `DESIGN.md` §9 says how the store keeps and restores such an output, or that no action has one
- [ ] #3 Tasks are created for what the answer makes possible, and the line of `DESIGN.md` that names this spike is removed
<!-- AC:END -->
