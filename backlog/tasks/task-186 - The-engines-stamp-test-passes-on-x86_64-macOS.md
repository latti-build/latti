---
id: TASK-186
title: The engine's stamp test passes on x86_64 macOS
status: In Progress
assignee: []
created_date: '2026-12-03T09:38:44Z'
updated_date: '2026-12-03T14:48:50Z'
labels:
  - engine
  - repo-ci
dependencies: []
references:
  - latti-engine/test/Task.hs
  - latti-engine/src/Latti/Engine/Digest.hs
type: chore
ordinal: 201500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
On the x86_64-macos CI job (macos-15-intel) the latti-engine `task` suite fails `kept: a file whose stamp stands is not read: (fromList [parity],fromList [("file note",1)])`, every run since the case landed (495952ed, 30 Nov; e.g. run 46880024713). aarch64-macos, Linux and Windows pass. The case rewrites `note` with other bytes of the same size and puts back the modification time it read with getModificationTime/setModificationTime; the session then finds a stamp that differs and reads the file. The likely cause, not yet confirmed on that runner, is that the round trip through setModificationTime does not restore the nanoseconds there, so the test, not the engine, is wrong. Confirm before changing anything: print both stamps on that runner.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The cause of the different stamp on macos-15-intel is known and stated in the task's notes
- [ ] #2 The case still tests that a file whose stamp stands is not read, and passes on every CI platform
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Confirm the cause on the runner with a diagnostic branch (done).
2. Give the note a modification time of a whole second before the session that hashes it, and the same one after the rewrite, so no time read back is set again.
3. Verify on CI on every platform.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Cause, confirmed on macos-15-intel (run 47127536992, job 144327970335, a diagnostic that printed both times): the modification time read was 2026-12-03 14:47:45.242458601 UTC, and the one read back after setModificationTime 14:47:45.242458 UTC. setModificationTime keeps microseconds there: directory (and unix) built without utimensat fall back to utimes, which takes a timeval. The engine stamps in nanoseconds, so the stamp differed and the session read the file. The test, not the engine, was wrong.
<!-- SECTION:NOTES:END -->
