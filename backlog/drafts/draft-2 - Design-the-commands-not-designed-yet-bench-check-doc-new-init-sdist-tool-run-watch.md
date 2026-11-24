---
id: DRAFT-2
title: >-
  Design the commands not designed yet: bench, check, doc, new, init, sdist,
  tool run, --watch
status: Draft
assignee: []
created_date: '2026-11-24T08:01:26Z'
labels: []
dependencies: []
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §13 names commands that have not been reviewed as a whole: `bench`, `check` (typecheck only, `-fno-code`), `doc` (`--open`), `new` and `init`, `sdist`, `tool run` (the `uvx` analogue) and `--watch` on `build`. Each needs a design before it is a task: what it does, its flags, its output and its exit codes, against clig.dev.

The names of commands and flags are one-way once documented; their behaviour is two-way. The other commands of that list have a spike each: `add` and `remove` (TASK-43), `tree` (TASK-42), `why` (TASK-33), `clean` (TASK-98).
<!-- SECTION:DESCRIPTION:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
