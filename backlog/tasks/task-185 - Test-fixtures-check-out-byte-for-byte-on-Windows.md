---
id: TASK-185
title: Test fixtures check out byte for byte on Windows
status: In Progress
assignee: []
created_date: '2026-12-03T09:38:44Z'
updated_date: '2026-12-03T09:53:18Z'
labels:
  - repo-ci
  - windows
dependencies: []
references:
  - latti/test/Relax.hs
type: chore
ordinal: 200500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
On Windows CI the `relax` test suite fails: `FAIL test/relax-ranges.txt: ((>=0.3 && <0.4) || (>=0.4.1.0 && <0.7)) does not read back as written` (since 24 Nov, e.g. run 46880024713). The repository has no .gitattributes, and Git on the Windows runners checks text files out with CRLF (core.autocrlf), so each line `B8.lines` reads ends in `\r` and does not equal its rendering. Any test that compares a checked-out file's bytes is exposed the same way.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A checkout on Windows has the same bytes as on Linux for the files tests read, without each test stripping carriage returns
- [ ] #2 The relax test suite passes on the Windows CI job
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Added .gitattributes with `* -text`: no tracked text file has a CR (only binaries under www/ do), so no file needs conversion. Checked in a scratch Git repository cloned with core.autocrlf=true: without the attribute latti/test/relax-ranges.txt checked out with 616 CRs; with it, byte-identical to the committed file. The Windows CI run is still to confirm.
<!-- SECTION:NOTES:END -->
