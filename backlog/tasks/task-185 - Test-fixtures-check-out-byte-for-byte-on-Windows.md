---
id: TASK-185
title: Test fixtures check out byte for byte on Windows
status: Done
assignee: []
created_date: '2026-12-03T09:38:44Z'
updated_date: '2026-12-03T10:18:35Z'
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
- [x] #1 A checkout on Windows has the same bytes as on Linux for the files tests read, without each test stripping carriage returns
- [x] #2 The relax test suite passes on the Windows CI job
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Added .gitattributes with `* -text`: no tracked text file has a CR (only binaries under www/ do), so no file needs conversion. Checked in a scratch Git repository cloned with core.autocrlf=true: without the attribute latti/test/relax-ranges.txt checked out with 616 CRs; with it, byte-identical to the committed file. The Windows CI run is still to confirm.

CI run 47082401687 (workflow_dispatch on ci-windows-fixes at db6dca23): Build x86_64-windows passes all 21 suites (workspace: 6 cases passed; relax: 106467 ranges, 616 of the pinned packages, 0 disagreements); x86_64-linux, aarch64-linux, aarch64-macos and bootstrap / linux pass. x86_64-macos fails only TASK-186's stamp case. Locally on Linux: cabal test all, 21 suites PASS; cabal run latti-projects, 8 projects ok.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
.gitattributes now holds `* -text`: no file is converted on checkout, so a Windows checkout has the committed bytes. Every tracked text file is LF. Verified in a scratch Git repository with core.autocrlf=true (616 CRs in relax-ranges.txt without the attribute, none with it) and on the Windows CI job, where the relax suite passes.
<!-- SECTION:FINAL_SUMMARY:END -->
