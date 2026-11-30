---
id: TASK-151
title: >-
  A planning key cancelled because a sibling failed is brought up to date when
  it is asked for again
status: Done
assignee:
  - '@claude'
created_date: '2026-11-30T12:13:40Z'
updated_date: '2026-11-30T13:23:39Z'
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
- [x] #1 A key whose computation was cancelled is not recorded as failed: a later demand in the session brings it up to date
- [x] #2 A demand that meets a key another chain was cancelled on gets the key's value or what the key itself threw, never `AsyncCancelled`
- [x] #3 `latti-engine`'s `task` suite covers a need cancelled by a failing sibling and asked for again
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Add a case to latti-engine's task suite (test/Task.hs): a toy of three keys per stage, an input that throws once its sibling is held, an input held while it is digested (the claim) or while its value is read (the action run once), and the task that needs both; gates are MVars, so the order does not depend on sleeps. Check: the task throws the failing input's error; the held input, asked for again once released, has its value; a second chain that demands the held input while the first is cancelled on it gets the value. See it fail on the code as it is.
2. Latti.Engine.Task: tell an asynchronous exception apart, as the scheduler's trySync does (SomeAsyncException). In claim, a computation ended by one releases the claim (the slot leaves the session's map, which wakes the waiters, and the next demand claims the key) and the exception goes on; the claim is masked from the moment the slot is taken to its publication or release, so a claimed slot is never left unpublished. In once, the cell stays empty and the exception goes on, so the next demand runs the action.
3. Say in the module's comments what a cancelled key is. DESIGN.md does not state the behaviour and does not change.
4. cabal build -j2 all, cabal test -j2 all.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Seen failing on the code as it was: the new case of the `task` suite reported `the cancelled need has its value` as `AsyncCancelled` four times (held while digested or while read, asked for again later or by a chain that was waiting), then `5 cases passed` with the fix, 40 runs of 40. The claim is masked from the moment the slot is claimed, not only around its publication: an interrupt between the two would have left a claimed slot that no one publishes.

Integrated on one line with the other changes of the day and checked there: `cabal build all` and `cabal test all` pass (16 suites), `latti-projects` passes on its nine projects, and `bootstrap/check.sh` reports the committed export is the fixpoint.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
A key whose computation an asynchronous exception ends has no outcome. `Latti.Engine.Task` memoised an outcome in two places, and both recorded whatever was thrown, `AsyncCancelled` included: the slot of a claimed key (`claim`) and the action that reads a result's value on the first demand (`once`). Both now tell an interrupt apart, as the scheduler does for actions (`SomeAsyncException`). In `claim` an interrupt releases the claim: the slot leaves the session's map, which wakes the waiters, the first of them claims the key, and the exception goes on to the chain it was thrown to. The claim is masked from the moment the slot is taken to the moment it is published or released, so a claimed slot is never left with its waiters; waiting for another claimant stays interruptible. In `once` the cell stays empty and the next demand runs the action.

Not changed: an exception that is not asynchronous is the key's outcome as before, and so is `BlockedIndefinitelyOnSTM`, which two chains that wait on each other may get.

Verified: the `task` suite has a new case, `cancelled`, on a toy of three keys ordered by gates, not by sleeps: an input that throws once its sibling is under way, an input held while it is digested (the claim) or while its value is read (the action run once), and the task that needs both. For each stage it checks that the task throws what the sibling threw and that the held input, once released, has its value, asked for again later and by a second chain that was waiting on it. On the code as it was the four demands got `AsyncCancelled`; with the fix `5 cases passed`, 40 runs of 40. `cabal build -j2 all` and `cabal test -j2 all` pass (15 suites). `latti-projects` and the bootstrap check were not run in this workspace. No module, dependency or export changes; `DESIGN.md` does not state the behaviour and is unchanged.
<!-- SECTION:FINAL_SUMMARY:END -->
