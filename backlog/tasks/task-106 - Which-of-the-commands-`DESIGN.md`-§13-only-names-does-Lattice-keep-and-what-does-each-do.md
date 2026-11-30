---
id: TASK-106
title: >-
  Which of the commands `DESIGN.md` §13 only names does Lattice keep, and what
  does each do?
status: To Do
assignee: []
created_date: '2026-11-24T08:12:37Z'
updated_date: '2026-11-30T09:11:01Z'
labels:
  - cli
dependencies: []
priority: low
type: spike
ordinal: 178000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §13 names commands that have no design and have not been reviewed as a whole: `bench`, `check` (typecheck only, `-fno-code`), `doc` (`--open`), `new` and `init` (minimal templates), `sdist`, `tool run` (the `uvx` analogue, which §1 puts in scope and which `--with` outside a project points at), `--watch` on `build` and `test`, and shell completions. No feature task can be written for any of them: what each does, its flags, its output and its exit codes are not written down, and some may be cut.

They are held together on purpose, as one review of the command surface against clig.dev. Its result is the list of commands kept and cut, and a spike or a task for each one kept. The other commands of §13's list have a spike each: `upgrade` (TASK-126), `add` and `remove` (TASK-43), `tree` (TASK-42), `why` (TASK-33), `clean` (TASK-98), and the command that prints the target-level record (TASK-105).

The names of commands and flags are one-way once documented; their behaviour is two-way. It settles when the first of these commands is wanted by someone using `latti`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §13 says what each command it keeps does, and the ones it cuts are in §15 with the reason
- [ ] #2 A spike or task is created for each command kept
<!-- AC:END -->
