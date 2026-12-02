---
id: TASK-69
title: CI checks the bootstrap fixpoint on Windows
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T06:05:03Z'
labels:
  - windows-export
  - windows
  - repo-ci
milestone: m-12
dependencies:
  - TASK-29
type: chore
ordinal: 137000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Only the Linux export is committed under `bootstrap/`, and CI's fixpoint check (the `bootstrap` workflow) runs on Linux only. So on Windows `mise run bootstrap` has nothing to build from, and nothing checks that the Windows rendering of the export (`DESIGN.md` §13) stays a fixpoint as the exporter changes: it was checked by hand, from a lock solved on the machine.

The export is made with `--locked` (`bootstrap/export.sh`), and `latti.lock` covers `x86_64-linux` alone: on Windows the plan adds `temporary` and `zlib-clib`. So a committed Windows export waits for one lock that covers Windows (`DESIGN.md` §5, universal resolution).

`bootstrap/bootstrap.sh`, `bootstrap/export.sh` and `bootstrap/check.sh` are written with an MSYS `sh` in mind (the `mingw32` case, `latti.exe`) and have run on Linux only; `bootstrap.sh` stops where the machine's export is missing, so Windows first runs them here. The export's generated scripts need `sh` on Windows too. An export belongs to one GHC installation (`ghc-packages`, `ghc-bindist`), so the CI job installs the binary distribution the export names, as the Linux job does. It needs a Windows machine with GHC, `ninja`, `curl`, `tar` and an MSYS `sh`.

Depends on TASK-29: the one `latti.lock` covers Windows, so that the export is made from it with `--locked`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A Windows export is committed under `bootstrap/`, made with `--locked` from the one `latti.lock`
- [ ] #2 `bootstrap.sh`, `export.sh` and `check.sh` run under an MSYS `sh` on Windows
- [ ] #3 The `bootstrap` workflow has a Windows job, and its fixpoint check passes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
