---
id: TASK-70
title: Each file stamped once a run
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T03:59:23Z'
labels:
  - no-op
  - engine
milestone: m-7
dependencies: []
type: enhancement
ordinal: 138000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`fileDigest` (`Latti.Engine.Digest`) reads a file's modification time and its size with two calls, and remembers neither for the run, so a file that many actions read is stamped once for each of them: 18,406 stats over 9,848 paths for a no-op `latti build latti:exe:latti` on this repository, where Ninja makes 4,305 for the same graph. A no-op build is to take a few hundred milliseconds (`DESIGN.md` §8), and the engine's check of a graph with nothing to do was a tenth of its allocation.

Those numbers predate the configured unit (TASK-53) and the graph of `OsPath`s. The baseline is retaken first, with the same commands, and recorded with the index state it was measured at.

A file an action has just written is another matter: the stamp taken before the write is not the file's (`fileDigestAfterWrite`).

The measurement is taken with the command TASK-166 adds, where it exists.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A no-op `latti build latti:exe:latti` on this repository makes at most one stat call for each distinct path the engine checks, counted with `strace -c`; the counts before and after are in the notes
- [ ] #2 A file's modification time and its size are read with one call
- [ ] #3 `latti-engine`'s suite shows that a file an action writes during a run is stamped again after the write
- [ ] #4 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after on this repository, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes with the index state
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
