---
id: DRAFT-15
title: Inputs from the command
status: Draft
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:14:18Z'
labels:
  - graph-constructor
dependencies:
  - TASK-45
type: enhancement
ordinal: 119000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Declaring an action checks that every input piece of its command is among its inputs and every output piece among its outputs (`Latti.Analysis.Graph.checkedAction`). Buck2 collects instead: an action's inputs are what its command names, plus hidden ones. `DESIGN.md` §8 (*commands are values*, *Later*) has Lattice collect an action's inputs from its command rather than check them, once no command holds a path as text.

Waits for that: every command's paths being pieces. A preprocessor's become pieces with TASK-45. The arguments of a configure script, of a Setup phase and of a test run, and the unit's own arguments for GHC, are text with paths in it (`Latti.Export` makes each with `map textArg`), and no task makes those pieces yet. Written as a task when one does.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 An action's inputs are collected from its command, plus the hidden ones it declares; none is listed beside the command and checked against it
- [ ] #2 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
