---
id: TASK-73
title: Each path stored once in the traces
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-01T14:34:12Z'
labels:
  - no-op
  - engine
dependencies: []
type: enhancement
ordinal: 141000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A trace holds the paths of its inputs, of what it discovered and of its outputs, each the key of a map (`Latti.Engine.Trace`), and the database is those maps serialised as they are. A path that a hundred actions read is written a hundred times: paths are 11.6 MB of the traces' 17 MB on this repository, of which 1.0 MB is distinct, and reading the traces was a twentieth of the allocation of a no-op `latti build`. The sizes predate the configured unit (TASK-53); they are retaken first.

This is the format `latti-engine` has today, a map in memory serialised on exit. The choice of a trace database (TASK-16) may replace it; that each path is stored once is then a requirement on what replaces it, and the sizes measured here are part of what that choice needs.

The measurement is taken with the command TASK-166 adds, where it exists.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Each path is stored once in the traces file: the file's size after a full build of this repository, and the bytes of it that are paths, are in the notes, before and after
- [ ] #2 A database in the format before is dropped and built again, not misread
- [ ] #3 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after on this repository, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes with the index state
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
