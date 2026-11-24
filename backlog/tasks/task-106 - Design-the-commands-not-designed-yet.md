---
id: TASK-106
title: Design the commands not designed yet
status: To Do
assignee: []
created_date: '2026-11-24T08:12:37Z'
labels:
  - cli
dependencies: []
priority: low
type: spike
ordinal: 178000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §13 names commands that have no design and have not been reviewed as a whole: `bench`, `check` (typecheck only, `-fno-code`), `doc` (`--open`), `new` and `init` (minimal templates), `upgrade` (moves locked versions and the index state, §5), `sdist`, `tool run` (the `uvx` analogue, which `--with` outside a project points at), `--watch` on `build` and `test`, and shell completions. Also undesigned: a diagnostic that several actions of a unit report shown once, for which GHC's `-fdiagnostics-as-json` is the input.

The names of commands and flags are one-way once documented; their behaviour is two-way. Each is reviewed against clig.dev. The other commands of §13's list have a spike each: `add` and `remove` (TASK-43), `tree` (TASK-42), `why` (TASK-33), `clean` (TASK-98), the target-level record's (TASK-105). Coarse: split it when it is picked up.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §13 has each command it keeps: what it does, its flags, its output and its exit codes; and the ones it cuts are in §15 with the reason
<!-- AC:END -->
