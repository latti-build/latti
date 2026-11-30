---
id: TASK-54
title: A planning task whose inputs stand is not computed again
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:18:19Z'
labels:
  - planning
  - engine
dependencies: []
priority: high
type: enhancement
ordinal: 122000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-engine` runs planning's tasks (`Latti.Engine.Task`; `DESIGN.md` §11, "Planning tasks") with no trace and no kept value: a session computes each key once and nothing outlives it, so every run plans from nothing. Planning is most of a no-op `latti build` (`latti/README.md`, "Planning runs whole on every invocation"), and every saving in planning rests on the engine bringing a task up to date where it now computes it.

The design has a verifying trace per task (round by round, the keys it fetched with the digests of their values, and the digest of its own value) and the value kept in its serialised form by key and digests. The values go in the engine's database as it is; its format is a question of its own (TASK-16). The engine's cache of file stamps (`Latti.Engine.Digest`) is there to digest a file input without reading it.

This is the engine's half, shown in `latti-engine`'s own suite over toy keys; `latti` keeping a session between runs is TASK-55. Whether an action's key and a planning key become one key space (TASK-96) may move where these traces live: answering it first avoids doing part of this over, which is a preference of order.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 In `latti-engine`'s suite, over a toy set of keys, a second run over an unchanged world computes no task
- [ ] #2 After an edit to one input, the tasks the edit reaches are computed again and no other
- [ ] #3 A task that runs again and computes the same value stops there: its dependents are not computed
- [ ] #4 A file that appears where one was looked for and not found is seen: the tasks that looked for it are computed again
- [ ] #5 A value is kept in its serialised form, by key and by the digests it was computed from, and read back only when a task that computes needs it; a key without a codec is computed every run
- [ ] #6 A file input whose stamp stands is digested without being read
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
