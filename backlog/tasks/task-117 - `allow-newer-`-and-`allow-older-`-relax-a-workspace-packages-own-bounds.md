---
id: TASK-117
title: '`allow-newer:` and `allow-older:` relax a workspace package''s own bounds'
status: Done
assignee: []
created_date: '2026-11-24T09:08:18Z'
updated_date: '2026-11-30T10:09:39Z'
labels:
  - solver
  - project
milestone: m-6
dependencies: []
type: bug
ordinal: 189000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §4 gives `allow-newer:` and `allow-older:` cabal-install's meaning, and cabal-install relaxes the bounds of workspace packages as it does those of releases from the index. `latti` relaxes only the index's releases. A workspace package with `build-depends: split >= 99` has no solution under `allow-older: all`, `allow-older: split` or `allow-older: PKG:split`, and one with `split < 0.1` has none under `allow-newer: split`; the same fields relax a dependency's bounds on the same project.

Cause: `removeBounds` (`Distribution.Client.Dependency`) rewrites the source index, which holds the workspace packages too (`basicInstallPolicy`), but `Latti.Solve` reads a workspace package from `wRoots`, the specifiers as they were given, and those shadow the index (`newEnv`, `releases`). The plan built from a resolution or from a lock (`Latti.LockedPlan`) takes the same specifiers.

No committed test resolves a project under either field: the `relax` suite covers the rewriting of a range, and the `projectfile` suite the reading of the fields.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A workspace package's own bound is relaxed by `allow-newer:` and by `allow-older:`, in each form (`all`, `DEP`, `PKG:DEP`, `*:DEP`, `PKG:^DEP`), as a dependency's is
- [x] #2 The lock such a resolution writes is accepted by `--locked`, and is refused once the field is removed
- [x] #3 A committed test resolves a project under each field, for a workspace package's bound and for a dependency's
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
1. `Latti.Solve.newEnv`: a workspace package at a path is taken from the source index (`wSources`), which holds it with its bounds relaxed (`basicInstallPolicy` adds it before `removeBounds`), not from the specifier. `Latti.LockedPlan` already reads it there.
2. Tests: a `latti-projects` fixture that is only locked, never built: a workspace package whose own bound has no solution without the field, for `allow-newer:` and `allow-older:` in each form, and a dependency's bound relaxed by each field; `--locked` accepts the lock, and refuses it once the field is removed.
3. `latti/README.md`: the departure line goes.
<!-- SECTION:PLAN:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
`Latti.Solve.newEnv` took a workspace package at a path from the specifier, as its `.cabal` file was read, and that shadowed the source index, which holds the same package with its bounds relaxed (`basicInstallPolicy` adds it before `removeBounds` rewrites the index). It now takes it from the source index. That was the whole defect: `Latti.LockedPlan` already read a workspace package's model from the source index, so a plan from a lock needed no change, contrary to what the description supposed.

Verified with a new `latti-projects` fixture, `relax`, which is locked and never built. The package's own bound on `split` admits no release (`^>=99`, then `^>=0.0.1`); under `allow-older:` and under `allow-newer:`, in each form (`all`, `split`, `relax:split`, `*:split`, `relax:^split`), `latti lock` solves afresh and writes a lock; `--locked` accepts it without solving, and refuses it once the field is removed, naming the bound. A dependency's bound is covered too: `split-0.2.3.4` needs `base <4.17`, which `allow-newer: split:base` drops, and `boxes-0.1.3` needs `split >=0.2` where the package asks for `split-0.1.2.3`, which resolves only with `allow-older: boxes:split`. With the latti built before the change, `allow-older: relax:^split` gives no solution. `cabal build all` and `cabal test all` pass, `latti-projects` passes on its nine projects, and `bootstrap/check.sh` reports the committed export is the fixpoint.
<!-- SECTION:FINAL_SUMMARY:END -->
