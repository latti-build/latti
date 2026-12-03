---
id: TASK-184
title: A workspace member's .cabal path is written with / on every platform
status: To Do
assignee: []
created_date: '2026-12-03T09:38:43Z'
updated_date: '2026-12-03T09:38:57Z'
labels:
  - windows
  - planning
dependencies: []
references:
  - latti/src/Latti/Workspace.hs
  - latti/test/Workspace.hs
type: bug
ordinal: 199500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
On Windows CI the `workspace` test suite fails (runs since 24 Nov, e.g. GitHub Actions run 46880024713). A member named by its directory gets its .cabal path joined with System.FilePath's </> (latti/src/Latti/Workspace.hs, `map (entry </>) files`), so on Windows it is `a\a.cabal`; a member named by its file keeps the project file's text, `c/c.cabal`. The planning keys (`package-file a\a.cabal`, `package-file c/c.cabal`) and `memberCabalFile` therefore mix separators and differ by platform. The tests disagree too: the `a project file` case expects `"a" </> "a.cabal"` for a file member, the `kept` cases expect `/` for directory members; on Linux both read the same. DESIGN.md §8 (paths carry their root; a RelPath) and TASK-132 (a path in latti.lock is written with / on every platform) point to one form.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A member's .cabal path, and the planning keys built from it, use / as the separator on every platform, whether the member is named by its directory or its file
- [ ] #2 The workspace test suite states its expected paths with /, not </>, and passes on the Windows CI job
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
