---
id: TASK-145
title: The editor helper on Windows
status: To Do
assignee: []
created_date: '2026-11-30T09:05:10Z'
updated_date: '2026-12-02T03:59:22Z'
labels:
  - session
  - windows
milestone: m-11
dependencies:
  - TASK-81
type: chore
ordinal: 150400
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Windows is tier 1 (`DESIGN.md` §14), and two things `latti ide hie-bios` (TASK-81) relies on behave differently there and are checked nowhere:

- `-working-dir` with a drive letter, against which GHC resolves a unit's relative source and include paths;
- the `shell:` form of the cradle (`cradle: {bios: {shell: "latti ide hie-bios"}}`), which hie-bios runs through `cmd.exe` in place of `sh`. The helper reads `HIE_BIOS_ARG`, `HIE_BIOS_OUTPUT` and `HIE_BIOS_DEPS` from the environment so that one `hie.yaml` serves both shells (`DESIGN.md` §13).

Unit files are response files, and a Windows home directory with a full name has a space in it.

`latti-projects` does not run on Windows (TASK-66), so the check is made by hand on a Windows machine with GHC, on the `with-split` fixture, and the commands and their output go in this task's notes.

Depends on TASK-81: the helper.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 On Windows, `latti ide hie-bios` on `with-split`, in a directory whose path has a space, gives a session with which `ghc --make -fno-code` succeeds; the unit files' `-working-dir` has a drive letter
- [ ] #2 A `hie.yaml` with the `shell:` form, run by hie-bios under `cmd.exe`, gives the same arguments
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
