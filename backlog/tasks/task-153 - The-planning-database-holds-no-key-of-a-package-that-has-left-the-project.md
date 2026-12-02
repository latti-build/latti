---
id: TASK-153
title: The planning database holds no key of a package that has left the project
status: Done
assignee: []
created_date: '2026-11-30T13:39:05Z'
updated_date: '2026-12-02T08:57:17Z'
labels:
  - planning
  - engine
milestone: m-7
dependencies: []
type: enhancement
ordinal: 123500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti` keeps planning's traces and values between runs in `.latti/cache/planning`. A session starts from what the one before kept and writes back everything it started from, with what it computed in place (`sessionDatabase` in `Latti.Engine.Task`), so a key that nothing asks for any more stays for good: the file grows with every package, file and directory the project ever named, and each kept value is carried along.

Observed: a project of two packages `a` and `b`; after `packages:` loses `b` and its directory is deleted, two more runs of `latti build --dry-run` leave `package-file b/b.cabal` in `.latti/cache/planning` (2 occurrences, where there were 3).

Expected: what a project no longer names is gone from its database once `latti` has planned without it.

It is small today, when only the workspace stage is kept, and it grows with every stage that becomes planning tasks: a unit's analysis is a key per unit, and a unit id changes with its configuration. The format of the database is undecided (TASK-16), and a format that is appended to would need the same rule.

A run that reaches only part of planning must not cost the rest its traces: which keys a run may drop is the question the worker settles, and the criteria below are what any answer has to meet.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 After a workspace package leaves `packages:` and `latti` plans again, `.latti/cache/planning` names none of that package's keys
- [x] #2 A run that reaches only part of planning leaves the traces of the rest standing: the run after it computes no task it would not have computed otherwise
- [x] #3 `latti-engine`'s `task` suite covers a key that a later session no longer reaches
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
1. Rule (the worker's question): `sessionDatabase` keeps a kept key when the session brought it up to date, or when nothing needed it before (the command fetched it; a run that stops short leaves it and what its trace needs), or when the trace of a key that is kept needs it; a key whose name the key space no longer reads is dropped. So a key is dropped once every task that needed it has been computed again without it.
2. The file cache follows the inputs: the session records which files each input's digest consulted, the database keeps that per input, and a cached file digest is kept only while an input that is kept consulted it. The database's format number goes up.
3. `latti-engine` `task` suite: a key a later session no longer reaches is gone, with its input's file digest; a session that reaches part of the keys leaves the rest, and the session after computes nothing. The model (`TaskModel`) also checks that a demand asked again at once computes nothing.
4. `latti` `workspace` suite: a package that leaves `packages:` leaves no key and no path in the serialised database.
5. `latti/README.md` ('it never forgets a task'), Definition of Done.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Built as planned. The rule is in `sessionDatabase`'s comment (`Latti.Engine.Task`). What the worker settled and found:
- A kept key stays when the session brought it up to date, when no trace needed it before (the command fetches it, so a run that stops short leaves it and what it needs), or when the trace of a key that stays needs it. Not exact for a key the command fetches and a task also needs: it is dropped when that trace goes and the session did not fetch it, and is computed once more when next asked for.
- A key the session reached while checking an old trace stays for that session and goes with the next, so a database can hold one for one run longer. A package that leaves `packages:` is not reached: the project's value changes, and the workspace's trace fails at its first round.
- The file cache was part of the growth: `FileDigests` can now be watched for the files one reader asks for, the database keeps those per input, and a cached digest stays only while an input that stays asked for it. Database format 2; a database of format 1 is dropped with the warning `latti` already gives, and planning is computed once.
- The model's new check (a session's demands asked again at once compute no task it had not) first failed on a demand that fails: a failing need cancels the needs beside it, and which had finished is timing. The check is made where every demand gave a value.
- A broken rule (traces not followed) is caught by the chosen cases (`kept`, `forgotten`), not by the model's check, which asks the same keys again and so only keys the session reached.
- On this repository the database is 2.45 MB before and after: nothing in it was unreachable.
- For TASK-59 and TASK-60: a key the command fetches for each unit and that no kept task needs is never dropped (noted in TASK-59).
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The planning database no longer keeps what the project stopped naming. `sessionDatabase` writes back the kept tasks the session brought up to date, those the traces it keeps need, and those no trace ever needed (the ones the command fetches), so a run that stops short costs the rest nothing; a task that every task which needed it has been computed again without is dropped, with what only it needed, and so is a name the key space no longer reads. The cache of file digests follows the inputs: the session records the files each input's digest asks for (`watchingFileDigests`), and a digest stays only while an input that stays asked for it. The database format is 2.

Evidence: `latti-engine`'s `task` suite, case `forgotten`: the package that left the toy project is gone with its file, the file's name is nowhere in the serialised database, what the session did not reach stays and the session after computes nothing; the model's 400 cases with the new check that a demand asked again computes no new task. `latti`'s `workspace` suite: after `b` leaves `packages:` the database has no key of `b` and has the others'. `cabal build all` with no warnings, `cabal test all` exit 0 (21 suites), `cabal run latti-projects` ok on nine fixtures, `sh bootstrap/check.sh`: 'is the fixpoint'. On this repository a no-op run still says 'Planning stands: no planning task computed.', also after a run that plans one package only.

`DESIGN.md` is unchanged; `latti/README.md` and `latti-engine/README.md` say what a session keeps.
<!-- SECTION:FINAL_SUMMARY:END -->
