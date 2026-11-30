---
id: TASK-85
title: Terminal text as Text
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:14:32Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 153000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Text a person reads, on the terminal or in a log, is `Text` (`DESIGN.md` §14, *Paths, text and order*). `Latti.Process` decodes a line of a process's output to `Text` and unpacks it to a `String` (`readLines`), which `Latti.Console` and `Latti.Logger` pack again to render; the logger's message holds a `String`. Every line a compiler prints makes the round trip.

The boundary is those three modules. The logger's functions are called 162 times from 31 modules, inherited `Distribution.*` ones among them, which build their messages as `String`s from `Cabal-syntax`'s pretty-printer. Moving every caller is not this task: a caller that has only a `String` packs it where it calls.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `Latti.Logger`'s message and status and `Latti.Console`'s lines hold `Text`, and `Latti.Process` hands a line of a process's output on as `Text`: none of the three modules calls `T.pack` or `T.unpack`
- [ ] #2 The logger's and the console's functions take `Text`; a caller that has only a `String` packs it where it calls
- [ ] #3 What `latti build` prints for the `latti-projects` fixtures, on a terminal and with `--message-format json`, is the same before and after, compared in the notes
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
