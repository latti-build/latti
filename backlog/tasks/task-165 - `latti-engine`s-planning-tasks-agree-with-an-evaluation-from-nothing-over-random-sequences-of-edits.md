---
id: TASK-165
title: >-
  `latti-engine`'s planning tasks agree with an evaluation from nothing over
  random sequences of edits
status: Done
assignee: []
created_date: '2026-12-01T14:33:54Z'
updated_date: '2026-12-02T07:27:29Z'
labels:
  - engine
  - planning
milestone: m-7
dependencies: []
priority: high
type: chore
ordinal: 125700
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A kept planning session is correct when, whatever happened before, a demand gives what an evaluation from nothing gives. What checks it today is a set of chosen cases: `latti-engine`'s `task` suite over toy keys (TASK-54, TASK-151), and `latti-projects`' `PlanAfterEdit` steps, each one edit on one fixture compared with a plan made from nothing (`DESIGN.md` §8, "The oracle is a plan made from nothing"). The bugs of incremental evaluation live in sequences: a key a trace names that a later edit stops naming, a failure kept past the edit that removed its cause, a cancelled demand recorded as an outcome (TASK-151 was one, found by hand). Each stage that becomes planning tasks (TASK-58, TASK-59) adds keys per package and per unit, and with them more of these paths.

Who benefits: whoever changes `Latti.Engine.Task` or moves a stage of planning onto it, who then has a check that searches the sequences instead of a list that names some of them. The check is of the engine's semantics, over a toy world in the engine's own suite; it is not an integration harness for `latti`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A model-based property in `latti-engine`'s `task` suite generates sequences of steps over a toy world (a file's contents changed, a file created or deleted, a directory's listing changed, a key demanded) and, after every demand, compares the session kept from the step before, its database written and read back as between two runs, with an evaluation of the same world from nothing: the same value, or the same failure
- [x] #2 The toy tasks include one whose second round is named by a value of its first, so that an edit stops naming a key a trace holds, and one that computes the same value after an edit to its inputs
- [x] #3 Some inputs and tasks fail in some states of the world: the kept session reports the failure the evaluation from nothing reports, and once an edit removes its cause, the next demand gives the value the evaluation from nothing gives
- [x] #4 A step may cancel a demand while it runs, and the demand after it agrees with the evaluation from nothing
- [x] #5 A failing sequence is shrunk to a minimal one and printed with the seed that reruns it
- [x] #6 `cabal test latti-engine` runs the property at its default number of cases in under a minute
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
1. A module TaskModel beside the task suite's Task.hs: a world in memory (two directories of three files), toy keys in the shapes that go wrong in sequences (a second round named by a value, a value that survives an edit, an input and a task that fail, a task without a codec under a kept one), inputs that can block at a counted read so a demand can be interrupted.
2. Steps as data: edits, a session demanding some keys, a session interrupted mid-demand. Each session resumes from the last database after serialise/deserialise; after every demand the same key is asked of a new session.
3. A generator on a SplitMix step (no new dependency), shrinking by leaving chunks of steps out, the seed and case count from the environment, the failing case printed.
4. Coverage counters that fail the suite when the cases never reach failures, recoveries, interruptions, no-op demands or early cutoff.
5. Check the check: break the engine in a scratch copy (keep a failure past its cause, skip a round of a trace) and see the property find and shrink it.
6. Wire into the task suite, time it, run the Definition of Done.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
The world is in memory, not on disk: the property is of the engine's semantics, a case is tens of sessions, and a file system's stamps would make it slow and its failures hard to make again. The file-stamp path keeps its chosen cases in Task.hs.

Checking the check: the engine was broken three ways in turn and restored (the source compared byte for byte afterwards). Only the first round of a trace verified: found, shrunk from 27 steps to 4 (a file that names another, a demand, the file rewritten, a demand of Total). A task computed again keeping the digest its trace had, so that its dependents stand: found, shrunk from 12 steps to 3 (demand Total, write a file, demand Total: 0 against 5). An interrupt recorded as the key's outcome, which is TASK-151's bug: found, shrunk from 27 steps to 2 (the kept session fails with AsyncCancelled). A fourth, a trace not replaced when its task is computed again, makes sessions compute more and changes no value: the property does not see it, by design, and three chosen cases of the suite do.

A demand's outcome is taken in a thread of its own, so that an interrupt a session kept as a failure is an outcome to compare and not the end of the test.

The seed fixes the steps, not which input of a round an interrupt finds being read; the compared outcomes do not depend on it, and the counters of the last line move by a few between runs.

12000 more cases on the engine as it is (seeds 1, 7 and 424242, 4000 each, about 80000 demands each): no disagreement.

latti-projects failed twice before it passed, on one fixture each time (hooks, then with-split), because hackage.haskell.org answered HTTP 503 to .cabal revision downloads of the exported Ninja build; the third run passed on all nine. Recorded as TASK-183.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
latti-engine's task suite has a model-based property, test/TaskModel.hs: 400 random cases of 5 to 40 steps over a world of two directories of three files held in memory. A step writes, creates or deletes a file, makes or removes a directory, demands one to three keys in a session, or demands a key and interrupts it at a counted input read, then demands it again in the same session or leaves it to the next. Every session starts from the database of the one before after a round trip through its serialised form, and after every demand the same key is asked of a session that starts from nothing: the same value, or the same failure.

The toy tasks: Pointer and Sum, whose second round is named by a value of the first; Parity and Count, which compute the value they had after an edit; Must, an input that fails when its file is gone, and Strict, a task that fails when its file holds no number; Names, without a codec, under the kept Count; Total over the kept ones. The suite also fails when the cases never reach a failure, a value after a failure, an interrupt, a demand that computes nothing or an early cutoff. A failing case is shrunk, steps first and then the keys of each demand, and printed with its seed; LATTI_TASK_SEED and LATTI_TASK_CASES set the seed and the number of cases. No dependency was added: the generator is a SplitMix step. latti-engine/README.md describes it.

Verified: the default run compares 7482 demands (1523 failed, 93 gave a value after failing, 297 interrupted, about 2150 computed nothing, about 365 cut off); three deliberately broken engines are each found and shrunk to 2 to 4 steps (notes); cabal test latti-engine takes 11 s; cabal build all and cabal test all exit 0; cabal run latti-projects passes on all nine fixtures; sh bootstrap/check.sh reports the fixpoint (mise does not start in the agent's sandbox). DESIGN.md is unchanged.
<!-- SECTION:FINAL_SUMMARY:END -->
