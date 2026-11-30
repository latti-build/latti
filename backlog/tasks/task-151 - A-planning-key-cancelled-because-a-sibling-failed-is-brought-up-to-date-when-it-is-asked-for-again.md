---
id: TASK-151
title: >-
  A planning key cancelled because a sibling failed is brought up to date when
  it is asked for again
status: To Do
assignee: []
created_date: '2026-11-30T12:13:40Z'
labels:
  - engine
  - planning
dependencies: []
type: bug
ordinal: 122700
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A session of planning tasks (`Latti.Engine.Task`) fetches the needs of a round concurrently, and when one of them throws, the others are cancelled. A cancelled key keeps the cancellation as its outcome: every later demand of it in the same session throws `AsyncCancelled`, where the module says that what a demand gets is what the input or the task threw.

Observed: with a task that needs an input that throws at once and an input that takes 300 ms, `fetch` of the task throws the first input's error, and a later `fetch` of the slow input in the same session throws `AsyncCancelled`.

Expected: the slow input is read, and its value returned; a key that was cancelled was never brought up to date.

To reproduce: three toy keys, `Bad` (a `valueSource` that throws), `Slow` (a `valueSource` that waits and returns 1) and `Both` (`compute ((,) <$> need Bad <*> need Slow)`); `try (fetch s Both)`, then `fetch s Slow`.

Cause: `claim` records whatever the computation threw, with `try` at `SomeException`, an asynchronous exception included, and the action that reads an input's value on demand (`once`) does the same. `Latti.Engine.Scheduler` tells an interrupt apart for the actions (`Interrupted`); the task layer does not.

`latti` stops at the first planning error today, so it shows only where two chains of demands race to report: the one that meets the cancelled key reports `AsyncCancelled` in place of the error that caused it. It matters more once a session outlives a failure, or a failed task is kept apart from the others (`--keep-going` in planning).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A key whose computation was cancelled is not recorded as failed: a later demand in the session brings it up to date
- [ ] #2 A demand that meets a key another chain was cancelled on gets the key's value or what the key itself threw, never `AsyncCancelled`
- [ ] #3 `latti-engine`'s `task` suite covers a need cancelled by a failing sibling and asked for again
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
