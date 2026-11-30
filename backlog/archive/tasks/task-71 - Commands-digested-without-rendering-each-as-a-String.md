---
id: TASK-71
title: Commands digested without rendering each as a String
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:14:33Z'
labels:
  - no-op
  - engine
dependencies: []
type: enhancement
ordinal: 139000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A command is rendered as a `String` to be digested, on every run: a twenty-fifth of the allocation of a no-op `latti build`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A command is digested without being rendered as a `String`
- [ ] #2 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Already in the code when the task was written. `edgeCommandDigest` (`Latti.Build`) feeds the hash a tag and a count for each constructor and digests an argument piece by piece, a path from its bytes (`Latti.Path.pathTextUtf8`); the change that made a build's graph a graph of `OsPath`s (a9bfc7099e38) took out `arg = str . renderArg id`. `renderArg` is left only where an edge runs.

What is left of a `String` in the digest is a command's text pieces, which are `String`s until arguments are `OsString`s (TASK-86). Criterion 2's measurement was not taken for this change alone.
<!-- SECTION:FINAL_SUMMARY:END -->
