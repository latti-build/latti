---
id: TASK-54
title: A planning task whose inputs stand is not computed again
status: Done
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T12:13:40Z'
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
- [x] #1 In `latti-engine`'s suite, over a toy set of keys, a second run over an unchanged world computes no task
- [x] #2 After an edit to one input, the tasks the edit reaches are computed again and no other
- [x] #3 A task that runs again and computes the same value stops there: its dependents are not computed
- [x] #4 A file that appears where one was looked for and not found is seen: the tasks that looked for it are computed again
- [x] #5 A value is kept in its serialised form, by key and by the digests it was computed from, and read back only when a task that computes needs it; a key without a codec is computed every run
- [x] #6 A file input whose stamp stands is digested without being read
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
1. `Latti.Engine.Task`: an input is a `Source`, which gives its digest and, apart, the action that reads its value: a file from its stamp through `Latti.Engine.Digest`'s cache, a listing and a register from what they read. A computed key is `Computed`, run every session, or `Kept` with a codec.
2. A kept key has a verifying trace: round by round, the keys it fetched with the digests of their values, and the digest of its own serialised value. To bring it up to date the engine checks the trace round by round, bringing each recorded key up to date by name, so `Tasks` gains the inverse of `keyName`. A trace that stands gives the key its recorded digest with nothing computed or read; a value is decoded from the store only when a task that computes, or the caller, asks for it.
3. A `TaskDatabase` (traces, kept values, the file stamp cache) goes into a session and comes out of it; it has a `Serialise` instance and no file of its own, which is for `latti` to decide when it keeps a session between runs (TASK-55).
4. `latti-engine`'s `task` suite: the six criteria over the toy keys, each second session started from the first one's database after a round trip through its serialised form.
5. `Latti.Workspace` and the two suites that define keys follow the new `Definition`; `latti` still starts every session empty, so its behaviour and exports do not change (`export-diff`).
<!-- SECTION:PLAN:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
`Latti.Engine.Task` now brings a task up to date from what an earlier session kept, as `DESIGN.md` §11 has it.

- An input is a `Source`: its digest, and apart from it the action that reads its value, run at most once and only when the value is asked for. A file's digest comes from its stamp through the cache of `Latti.Engine.Digest` (`fileSource`); a listing and a register are read to be digested (`listingSource`, `valueSource`).
- A computed key is `Computed`, run in every session, or `Kept` with a codec. A kept task has a verifying trace: round by round, the keys it fetched with their digests, and the digest of its serialised value. The session checks the trace a round at a time, bringing each recorded key up to date; when every round stands the task has its recorded digest with nothing computed, and its value is decoded only for a task that computes or for the caller. A task computed again with the value it had leaves its dependents standing.
- A trace names its keys, and a later session must find them, so `Tasks` gains `keyNamed`, the inverse of `keyName`. A name that is no key's makes the trace not stand.
- What a session keeps is a `TaskDatabase` (`resumeSession`, `sessionDatabase`): the traces, the values by the digest of what they were computed from, and the file stamp cache. It has a `Serialise` instance and no file of its own; where `latti` writes it is TASK-55, and its format is open with the traces' (TASK-16). One trace and one value a task, where an action keeps several.
- A task that fetched a key without a digest (a `Computed` one) records no trace, so it is computed in every session too. A kept value that is gone or does not decode is computed after all.

`Latti.Workspace` follows the new `Definition`: its inputs are sources and it reads its keys back from their names. Its tasks have no codec yet and `latti` starts every session from nothing, so `latti` behaves as before (TASK-55).

Verified in `latti-engine`'s `task` suite, over the toy keys, each session started from the database of the one before after a round trip through `serialise`: over an unchanged world no task is computed and no input is read; an edit to one package's file computes that package and the workspace and no other; a note rewritten with other bytes and the same parity computes the parity alone; a file and a directory that appear where they were looked for are seen; only what the caller asked for is read back when nothing computes, and what the workspace computes with is read back when it does; a task without a codec and the kept task over it are computed in every session; and a note rewritten under the stamp it had is not read. `cabal build all` and `cabal test all` pass (15 suites), `bootstrap/export-diff.sh` finds no difference in the exports of 10 projects against the latti built before, `latti-projects` passes on its nine projects, and `bootstrap/check.sh` reports the committed export is the fixpoint.

Not covered by a test: a trace that names a key which no longer exists, and a kept value that is missing or does not decode; both fall back to computing.
<!-- SECTION:FINAL_SUMMARY:END -->
