---
id: TASK-96
title: When are the programs that analysis needs built and run?
status: To Do
assignee: []
created_date: '2026-11-24T07:59:30Z'
updated_date: '2026-11-30T09:18:19Z'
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
- [ ] #1 `DESIGN.md` §8 says when a program that analysis needs is built and run, for a Hooks unit's hooks and for `test-code-generators`
- [ ] #2 `DESIGN.md` §11 says whether an action's key and a planning key are one key space
- [ ] #3 Tasks are created for what the answer makes possible
<!-- AC:END -->
