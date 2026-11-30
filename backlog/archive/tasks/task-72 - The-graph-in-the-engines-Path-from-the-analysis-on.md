---
id: TASK-72
title: The graph in the engine's Path from the analysis on
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:14:33Z'
labels:
  - no-op
  - engine
dependencies: []
type: enhancement
ordinal: 140000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The analysis makes a graph of `FilePath`s, which is converted for the engine every run; making the engine's graph is a twelfth of the allocation of a no-op `latti build`. Rooted paths in the rest of `Latti.*` (TASK-48) removes the same conversion from the analysis's side; either can come first.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The graph is in the engine's `Path` from the analysis on, with no conversion for the engine on each run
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
The same conversion as the one TASK-130 removes, from the build's side: `planGraph`'s `traverse fromFilePath` on every run, and the engine's rules making each path their own. TASK-130 has this task's outcome as a criterion (a build's graph holds the engine's `Path` from the analysis on) and its measurement.
<!-- SECTION:FINAL_SUMMARY:END -->
