---
id: TASK-32
title: 'allow-older: in the project file'
status: Done
assignee:
  - '@claude'
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T07:07:38Z'
labels:
  - project
  - solver
milestone: m-3
dependencies: []
type: feature
ordinal: 81000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`Latti.ProjectFile` reads `allow-newer:` and not `allow-older:` (`DESIGN.md` §4).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `allow-older:` is read from the project file, and relaxes lower bounds in resolution as `allow-newer:` relaxes upper ones
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. `Latti.ProjectFile`: read `allow-older:` as `allow-newer:` is read (`pfAllowOlder`, raw elements in file order).
2. `projectFileToConfig`: parse the elements with the parser `allow-newer:` uses and set `projectConfigAllowOlder`. The rest exists: `resolveSolverSettings`, `removeLowerBounds`, `Latti.Relax` and the derived index's `relaxesPackage` check already take an `AllowOlder`.
3. Cases in the `projectfile` suite for the new field.
4. Check end to end on a scratch project: a lower bound no version meets fails to resolve, and resolves with `allow-older:`.
5. `DESIGN.md` §4 (implemented, out of the fields to add later), §2, and the READMEs and module headers that list the fields.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Only the reader was missing. `resolveSolverSettings`, `removeLowerBounds`, `Latti.Relax` and the derived index's `relaxesPackage` check already took an `AllowOlder`; `projectFileToConfig` never set one. `allow-newer:` and `allow-older:` now share one parser (`relaxDeps`), so the two fields read the same syntax and report the same error.

The `projectfile` suite pinned `allow-older:` as an unsupported field; that case is gone and five cases for the field are added.

Checked end to end on a scratch project (`older`, depending on `optparse-applicative ==0.19.0.0`, which needs `prettyprinter >=1.7 && <1.8`) with `constraints: prettyprinter < 1.7`:
- without the field, no solution;
- `allow-older: optparse-applicative:prettyprinter`, `prettyprinter`, `*:prettyprinter` and `all` each resolve, with `prettyprinter-1.6.2` in the lock;
- `allow-newer: optparse-applicative:prettyprinter` and `allow-older: text:prettyprinter` do not;
- `latti lock --locked` and `latti build --locked --dry-run` accept that lock, and with the field removed `--locked` refuses it ("optparse-applicative-0.19.0.0 needs prettyprinter >=1.7 && <1.8, and main has prettyprinter-1.6.2");
- `allow-older: foo >= 1` is an error naming the field and the forms it takes.

Found, and not fixed here: neither field relaxes a bound a workspace package states itself. `older` with `build-depends: split >= 99` fails under `allow-older: all`, and with `split < 0.1` under `allow-newer: split`. `removeBounds` rewrites the source index, which holds the workspace packages too (`basicInstallPolicy`), but `Latti.Solve` reads a workspace package from `wRoots`, the specifiers as given, which shadow the index (`newEnv`, `releases`). cabal-install relaxes workspace packages. It is `allow-newer:`'s behaviour today as well, so it is a bug of its own.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
`allow-older:` is read from the project file and relaxes lower bounds as `allow-newer:` relaxes upper ones, with cabal-install's syntax (`all`, `none`, `DEP`, `PKG:DEP`, `*:DEP`, `PKG:^DEP`).

The relaxation, the solver settings and the derived index's bypass already handled it; the change is the field in `Latti.ProjectFile` and one line in `projectFileToConfig`, which now parses both fields with one function. `DESIGN.md` §4 lists the field as implemented and §2 names it beside `allow-newer:`; the READMEs list it.

Verified: `cabal build all`; `cabal test all` (14 suites pass); `cabal run latti-projects` (8 projects ok); `sh bootstrap/check.sh` (the export is the fixpoint, unchanged); and by hand on a scratch project, in the notes.

Follow-up, not created: neither `allow-newer:` nor `allow-older:` relaxes a bound a workspace package states itself, where cabal-install does (cause in the notes). No committed test resolves a project under either field; the `projectfile` suite covers the reading only.
<!-- SECTION:FINAL_SUMMARY:END -->
