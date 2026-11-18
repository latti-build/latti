---
id: TASK-1
title: The graph constructor in latti
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels: []
dependencies: []
type: task
ordinal: 1000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A unit's analysis makes its nodes through an eDSL that declares outputs, binds them and hands back artifacts, instead of building the IR by hand (`DESIGN.md` §8, partial; the departure is in §17). It comes before the per-module split (TASK-15) because the split multiplies the places where a consumer recomputes a producer's path.

Built: a component's nodes and the graph's edges are made through the constructor (`Latti.Analysis.Graph`), with rooted paths (`Latti.Path`) and commands as values (`Latti.Cmd`), and so are the unit edges, the helpers' and the fetch and unpack edges; a unit hands its dependents the paths of what its actions wrote (`DESIGN.md` §8, "What a dependent reads of a unit"). Planning (TASK-2) and M0 build on that graph.

The subtasks are what is left. What each holds up is in its dependents; most hold up nothing.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §8 marks the graph constructor implemented, and §17 lists no departure from it
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 Every subtask is done or archived
<!-- DOD:END -->
