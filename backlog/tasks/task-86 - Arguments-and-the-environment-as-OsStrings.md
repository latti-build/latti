---
id: TASK-86
title: Arguments and the environment as OsStrings
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:13:38Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 154000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
What the operating system takes, a program's arguments and its environment, is an `OsString`, like a path (`DESIGN.md` §14, *Paths, text and order*): it is no more text than a path is, and a `String` reaches a process through the locale's encoding. Held as `String`s today: the text pieces of a command (`Latti.Cmd`'s `Text`), what a run puts in its environment (`Latti.Invocation`'s `EnvValue`), and the arguments and the environment that `latti run` passes on (`Latti.Run`). A `String` belongs in `Latti.Process`, where `process` takes one.

Every maker of a command gives text pieces (`textArg`): the GHC commands of `Latti.Analysis.Ghc` and the commands `Latti.Export` writes. A literal is ASCII and made with `unsafeEncodeUtf` (§14); the renderers, which write text, decode a piece where they write it.

A preprocessor's invocation holds its arguments as `String`s of its own until it is a command (TASK-45). Taken before that, this task changes those too: an order, not a dependency.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `Latti.Cmd`'s text pieces, a run's environment (`EnvValue`) and `Latti.Run`'s arguments and environment are `OsString`s
- [ ] #2 A `String` argument or environment value appears only in `Latti.Process`, and where `Cabal-syntax` or inherited code gives one, converted there
- [ ] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
