---
id: TASK-96
title: Decide when programs that run at analysis time are built and run
status: To Do
assignee: []
created_date: '2026-11-24T07:59:30Z'
labels:
  - planning
  - setup
dependencies: []
type: spike
ordinal: 168000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A Hooks unit's pre-configure hook and rules, and a test suite's `test-code-generators`, produce nodes, so they run before the graph exists; but running them means building them first, which the rule that analysis is a pure function of plan and providers does not cover (`DESIGN.md` §8, §3, §11).

Options: stage analysis, so that a unit whose analysis needs a program is analysed after that program's unit is built, the analysis being a planning task that fetches the program's output (§11, "Planning tasks"); or make those programs actions whose outputs add edges to pre-declared nodes, through a discovery edge as the module graph does.

One-way for the `latti-hooks` protocol, which is public and fixes when each hook is called; two-way for `test-code-generators`. It settles with `latti-hooks` (TASK-41, M4).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §8 says when a program that analysis needs is built and run, for a Hooks unit's hooks and for `test-code-generators`
- [ ] #2 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->
