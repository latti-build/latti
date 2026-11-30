---
id: TASK-47
title: Discovery files checked
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:12:05Z'
labels:
  - graph-constructor
  - engine
dependencies: []
type: enhancement
ordinal: 115000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The executor takes a path in a discovery edge's file that is neither a declared artifact nor a source for a source: `fetchPath` (`Latti.Engine.Scheduler`) digests any path that no action produces as a file, so a path under an output directory that no node writes goes unnoticed, and builds stale instead of failing (`DESIGN.md` §8, *the analysis declares artifacts*, and §11; `latti/README.md`, "Is it the design?"). It should refuse it, so that a dynamic output adding edges and never nodes is checked when the file is read rather than assumed.

The engine knows the producer of every output (`Latti.Engine.Rules.producer`) and nothing of which directories hold outputs, so its rules have to tell it what a source is.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The executor refuses a path in a discovery edge's file that is neither a declared artifact nor a source, and names the path
- [ ] #2 A case in `latti-engine`'s suite over a toy graph shows the error
- [ ] #3 The exports are unaffected
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
