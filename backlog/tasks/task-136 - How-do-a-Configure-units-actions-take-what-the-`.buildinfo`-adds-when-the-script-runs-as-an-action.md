---
id: TASK-136
title: >-
  How do a Configure unit's actions take what the `.buildinfo` adds, when the
  script runs as an action?
status: To Do
assignee: []
created_date: '2026-11-30T09:05:07Z'
updated_date: '2026-11-30T09:14:18Z'
labels:
  - graph-constructor
  - setup
dependencies: []
type: spike
ordinal: 183500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §3 and §8 make a Configure package's script an action: it writes `<pkg>.buildinfo`, "a second input of the unit's compile, link and register nodes", and the unit's provider carries the file as an artifact. They do not say how those nodes take what the file adds. An action's command is a value made when the graph is made (§8, *commands are values*), before the script runs, and a `.buildinfo` may hold any build field (§2): `include-dirs`, `cc-options` and `extra-libraries`, which change a command's arguments, and also `c-sources` or `other-modules`, which would add nodes, where §8 lets a dynamic output add edges and never nodes.

`latti` avoids the question: it runs the script while the graph is made, so that what the `.buildinfo` adds is in the actions (`latti/README.md`, "Is it the design?"). That is what keeps a Configure unit's analysis from being a planning task (TASK-59), and it is the work blocked: a provider that carries the `.buildinfo`, with no run of the script at analysis time, cannot be written until the answer is.

Options. The script is a program that runs before the graph exists, as a Hooks unit's rules are (§8; TASK-96), its unit's analysis a planning task that fetches the action's output. Or the commands take the fields at run time, from a response file that an action renders from the `.buildinfo`, and a field that would add a node is refused. Or the fields a `.buildinfo` may hold are narrowed to those that change arguments only. One-way for the export, whose commands a committed `build.ninja` holds and Ninja must run with latti absent (§13); two-way within `latti build`.

What settles it: which fields the `.buildinfo` templates of the index's Configure packages set, counted over the index, and whether the Ninja export can run the chosen form.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A document holds the count of the build fields that the `.buildinfo` templates of the index's Configure packages set, with the index state it was counted at
- [ ] #2 `DESIGN.md` §3 and §8 say how a Configure unit's compile, link and register nodes take what the `.buildinfo` adds, and what a field that would add a node is
- [ ] #3 Tasks that build the answer are created in the backlog, and the line of `DESIGN.md` that names this spike is removed
<!-- AC:END -->
